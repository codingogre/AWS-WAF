#!/bin/bash
# Comprehensive AWS Firewall Manager to Elastic Setup
# Architecture: Firewall Manager → Central S3 → Elastic Serverless Forwarder → Elastic
#
# Multi-account centralized WAF management with Elastic logging
# This script sets up EVERYTHING for production-grade WAF logging to Elastic

set -e

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_error() { echo -e "${RED}✗${NC} $1"; }
print_warning() { echo -e "${YELLOW}⚠${NC} $1"; }
print_info() { echo -e "${BLUE}ℹ${NC} $1"; }
print_section() { echo -e "\n${BLUE}========================================${NC}"; echo -e "${BLUE}$1${NC}"; echo -e "${BLUE}========================================${NC}\n"; }

echo ""
echo "╔════════════════════════════════════════════════════════════╗"
echo "║   AWS Firewall Manager to Elastic - Production Setup      ║"
echo "║   Multi-Account Centralized WAF Management                 ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""

# Configuration
REGION="us-east-1"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
CURRENT_USER=$(aws sts get-caller-identity --query Arn --output text)

# Pre-flight checks for AWS Organizations and Firewall Manager
print_section "Pre-Flight Checks"

echo "Current Account: $ACCOUNT_ID"
echo "Current User: $CURRENT_USER"
echo ""

# Check if AWS Organizations is enabled
print_info "Checking AWS Organizations status..."

ORG_ID=$(aws organizations describe-organization --query 'Organization.Id' --output text 2>/dev/null || echo "")

if [ -z "$ORG_ID" ]; then
    print_error "AWS Organizations is not enabled or you don't have access"
    echo ""
    echo "AWS Firewall Manager requires AWS Organizations."
    echo "Please enable AWS Organizations first:"
    echo "  https://console.aws.amazon.com/organizations/"
    echo ""
    exit 1
fi

print_success "AWS Organizations is enabled (ID: $ORG_ID)"

# Check if we're in the management account
MGMT_ACCOUNT=$(aws organizations describe-organization --query 'Organization.MasterAccountId' --output text 2>/dev/null)

if [ "$ACCOUNT_ID" != "$MGMT_ACCOUNT" ]; then
    print_warning "You are NOT in the management account"
    echo "  Current account: $ACCOUNT_ID"
    echo "  Management account: $MGMT_ACCOUNT"
    echo ""
    echo "You can either:"
    echo "  1. Run this from the management account, OR"
    echo "  2. Delegate Firewall Manager admin to this account"
    echo ""
    read -p "Continue anyway? (y/N): " CONTINUE
    if [[ ! "$CONTINUE" =~ ^[Yy]$ ]]; then
        echo "Aborted."
        exit 0
    fi
fi

# Collect required information
print_section "Configuration"

echo "Please provide the following information:"
echo ""

echo "Select AWS Region:"
echo ""
echo "[1]  us-east-1      (N. Virginia) - DEFAULT"
echo "[2]  us-east-2      (Ohio)"
echo "[3]  us-west-1      (N. California)"
echo "[4]  us-west-2      (Oregon)"
echo "[5]  eu-west-1      (Ireland)"
echo "[6]  eu-west-2      (London)"
echo "[7]  eu-central-1   (Frankfurt)"
echo "[8]  ap-southeast-1 (Singapore)"
echo "[9]  ap-southeast-2 (Sydney)"
echo "[10] ap-northeast-1 (Tokyo)"
echo ""

read -p "Select region number (press Enter for default): " REGION_CHOICE

case "$REGION_CHOICE" in
    ""|1) REGION="us-east-1" ;;
    2) REGION="us-east-2" ;;
    3) REGION="us-west-1" ;;
    4) REGION="us-west-2" ;;
    5) REGION="eu-west-1" ;;
    6) REGION="eu-west-2" ;;
    7) REGION="eu-central-1" ;;
    8) REGION="ap-southeast-1" ;;
    9) REGION="ap-southeast-2" ;;
    10) REGION="ap-northeast-1" ;;
    *)
        echo "Invalid selection, using default: us-east-1"
        REGION="us-east-1"
        ;;
esac

echo ""
echo "Selected region: $REGION"

# Firewall Manager Policy Scope Configuration
echo ""
echo "Firewall Manager Policy Scope:"
echo "Define which AWS accounts and resources to protect"
echo ""
echo "[1] All accounts in the organization (recommended)"
echo "[2] Specific organizational units (OUs)"
echo "[3] Specific accounts"
echo ""

read -p "Select scope option [default: 1]: " SCOPE_CHOICE
SCOPE_CHOICE=${SCOPE_CHOICE:-1}

# Collect scope details
INCLUDE_ACCOUNTS=""
EXCLUDE_ACCOUNTS=""
INCLUDE_OUS=""
SCOPE_DESCRIPTION=""

case "$SCOPE_CHOICE" in
    1)
        SCOPE_DESCRIPTION="All accounts in organization"
        ;;
    2)
        echo ""
        print_info "Listing Organizational Units..."
        ROOT_ID=$(aws organizations list-roots --query 'Roots[0].Id' --output text)

        aws organizations list-organizational-units-for-parent --parent-id "$ROOT_ID" \
            --query 'OrganizationalUnits[*].[Name,Id]' --output table 2>/dev/null || true

        echo ""
        read -p "Enter OU IDs to include (comma-separated, e.g., ou-xxx,ou-yyy): " INCLUDE_OUS
        read -p "Enter Account IDs to exclude (comma-separated, or press Enter to skip): " EXCLUDE_ACCOUNTS
        SCOPE_DESCRIPTION="Specific OUs: $INCLUDE_OUS"
        ;;
    3)
        echo ""
        print_info "Listing accounts in organization..."
        aws organizations list-accounts \
            --query 'Accounts[?Status==`ACTIVE`].[Name,Id,Email]' --output table 2>/dev/null || true

        echo ""
        read -p "Enter Account IDs to include (comma-separated): " INCLUDE_ACCOUNTS
        read -p "Enter Account IDs to exclude (comma-separated, or press Enter to skip): " EXCLUDE_ACCOUNTS
        SCOPE_DESCRIPTION="Specific accounts: $INCLUDE_ACCOUNTS"
        ;;
esac

# WAF Policy Configuration
echo ""
read -p "Firewall Manager Policy Name [default: FMS-WAF-Policy]: " POLICY_NAME
POLICY_NAME=${POLICY_NAME:-FMS-WAF-Policy}

read -p "Central S3 Bucket Name [default: aws-waf-logs-${ACCOUNT_ID}]: " S3_BUCKET
S3_BUCKET=${S3_BUCKET:-aws-waf-logs-${ACCOUNT_ID}}

# Validate bucket name starts with aws-waf-logs-
if [[ ! "$S3_BUCKET" =~ ^aws-waf-logs- ]]; then
    print_warning "Bucket name must start with 'aws-waf-logs-' for Firewall Manager"
    S3_BUCKET="aws-waf-logs-${S3_BUCKET}"
    echo "Adjusted bucket name to: $S3_BUCKET"
fi

# Auto-remediation configuration
echo ""
echo "Automatic Remediation:"
echo "[1] Monitor only (no auto-remediation) - RECOMMENDED"
echo "[2] Auto-remediate non-compliant resources"
echo ""

read -p "Select option [default: 1]: " REMEDIATION_CHOICE
REMEDIATION_CHOICE=${REMEDIATION_CHOICE:-1}

if [ "$REMEDIATION_CHOICE" = "2" ]; then
    AUTO_REMEDIATE=true
    REMEDIATION_ENABLED="Enabled - Auto-protect all ALBs"
else
    AUTO_REMEDIATE=false
    REMEDIATION_ENABLED="Disabled - Monitor only"
fi

echo ""
read -p "Elasticsearch URL (e.g., https://xxx.elastic-cloud.com:443 or https://your-es-host:9200): " ELASTIC_ENDPOINT
read -p "Elastic API Key: " -s ELASTIC_API_KEY
echo ""

# Summary
print_section "Configuration Summary"
echo "Organization:      $ORG_ID"
echo "Region:            $REGION"
echo "Admin Account:     $ACCOUNT_ID"
echo "Policy Name:       $POLICY_NAME"
echo "Policy Scope:      $SCOPE_DESCRIPTION"
echo "Auto-Remediation:  $REMEDIATION_ENABLED"
echo "S3 Bucket:         $S3_BUCKET"
echo "Elasticsearch URL: $ELASTIC_ENDPOINT"
echo ""

read -p "Proceed with setup? (y/N): " CONFIRM
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
fi

# Step 1: Set Firewall Manager Administrator
print_section "[1/8] Setting Firewall Manager Administrator Account"

# Check if AWS Organizations has all features enabled
print_info "Checking AWS Organizations configuration..."
ORG_FEATURES=$(aws organizations describe-organization --query 'Organization.FeatureSet' --output text 2>/dev/null || echo "")

if [ "$ORG_FEATURES" != "ALL" ]; then
    print_warning "AWS Organizations is not set to 'All Features' mode"
    echo "Current mode: $ORG_FEATURES"
    echo ""
    echo "Firewall Manager requires AWS Organizations to be in 'All Features' mode."
    echo "To enable all features:"
    echo "  1. Go to: https://console.aws.amazon.com/organizations/"
    echo "  2. Settings → Enable all features"
    echo ""
    read -p "Continue anyway? (y/N): " CONTINUE_ANYWAY
    if [[ ! "$CONTINUE_ANYWAY" =~ ^[Yy]$ ]]; then
        echo "Aborted."
        exit 1
    fi
fi

# Check if admin is already set
print_info "Checking for existing Firewall Manager administrator..."
FMS_ADMIN_CHECK=$(aws fms get-admin-account --region "$REGION" 2>&1)
FMS_CHECK_EXIT_CODE=$?

if [ $FMS_CHECK_EXIT_CODE -eq 0 ]; then
    CURRENT_ADMIN=$(echo "$FMS_ADMIN_CHECK" | grep -o '"AdminAccount": "[^"]*"' | sed 's/"AdminAccount": "\(.*\)"/\1/' || echo "")

    if [ -n "$CURRENT_ADMIN" ] && [ "$CURRENT_ADMIN" != "None" ]; then
        print_success "Firewall Manager administrator already set: $CURRENT_ADMIN"

        if [ "$CURRENT_ADMIN" != "$ACCOUNT_ID" ]; then
            print_warning "Current admin ($CURRENT_ADMIN) differs from this account ($ACCOUNT_ID)"
            echo "Continuing with existing admin account..."
        fi
    else
        # No admin set, need to set one
        print_info "No Firewall Manager administrator found. Setting this account as admin..."

        FMS_ASSOCIATE_OUTPUT=$(aws fms associate-admin-account --admin-account "$ACCOUNT_ID" --region "$REGION" 2>&1)
        FMS_ASSOCIATE_EXIT_CODE=$?

        if [ $FMS_ASSOCIATE_EXIT_CODE -eq 0 ]; then
            print_success "Set Firewall Manager administrator: $ACCOUNT_ID"
            echo "Waiting for admin account propagation (30 seconds)..."
            sleep 30
        else
            print_error "Failed to set Firewall Manager administrator"
            echo ""
            echo "Error details:"
            echo "$FMS_ASSOCIATE_OUTPUT"
            echo ""
            echo "Common causes:"
            echo "  1. Not running from the AWS Organizations management account"
            echo "     Management account: $MGMT_ACCOUNT"
            echo "     Current account: $ACCOUNT_ID"
            echo ""
            echo "  2. Missing IAM permissions (need fms:AssociateAdminAccount)"
            echo ""
            echo "  3. Region not supported for Firewall Manager"
            echo "     Current region: $REGION"
            echo ""
            echo "  4. AWS Organizations not in 'All Features' mode"
            echo ""
            exit 1
        fi
    fi
else
    # Error checking admin status
    print_error "Failed to check Firewall Manager administrator status"
    echo ""
    echo "Error details:"
    echo "$FMS_ADMIN_CHECK"
    echo ""

    if echo "$FMS_ADMIN_CHECK" | grep -q "ResourceNotFoundException"; then
        print_info "Firewall Manager not yet enabled in this region"
        print_info "Attempting to set up Firewall Manager administrator..."

        FMS_ASSOCIATE_OUTPUT=$(aws fms associate-admin-account --admin-account "$ACCOUNT_ID" --region "$REGION" 2>&1)
        FMS_ASSOCIATE_EXIT_CODE=$?

        if [ $FMS_ASSOCIATE_EXIT_CODE -eq 0 ]; then
            print_success "Set Firewall Manager administrator: $ACCOUNT_ID"
            echo "Waiting for admin account propagation (30 seconds)..."
            sleep 30
        else
            print_error "Failed to set Firewall Manager administrator"
            echo ""
            echo "Error details:"
            echo "$FMS_ASSOCIATE_OUTPUT"
            echo ""
            echo "Please check:"
            echo "  1. Running from management account: $MGMT_ACCOUNT"
            echo "  2. Have fms:AssociateAdminAccount permission"
            echo "  3. Region supports Firewall Manager: $REGION"
            echo ""
            exit 1
        fi
    else
        echo "Please verify:"
        echo "  1. You have permission to access Firewall Manager (fms:GetAdminAccount)"
        echo "  2. Region: $REGION supports Firewall Manager"
        echo "  3. Running from management account: $MGMT_ACCOUNT"
        echo ""
        exit 1
    fi
fi

# Step 2: Create Central S3 Bucket
print_section "[2/8] Creating Central S3 Bucket for WAF Logs"

if aws s3 ls "s3://${S3_BUCKET}" 2>/dev/null; then
    print_success "S3 bucket already exists: $S3_BUCKET"
else
    if [ "$REGION" = "us-east-1" ]; then
        aws s3 mb "s3://${S3_BUCKET}" --region "$REGION"
    else
        aws s3 mb "s3://${S3_BUCKET}" --region "$REGION" \
            --create-bucket-configuration LocationConstraint="$REGION"
    fi
    print_success "Created S3 bucket: $S3_BUCKET"
fi

# Bucket policy for WAF logging
cat > /tmp/waf-bucket-policy.json <<EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "AWSLogDeliveryWrite",
            "Effect": "Allow",
            "Principal": {
                "Service": "delivery.logs.amazonaws.com"
            },
            "Action": "s3:PutObject",
            "Resource": "arn:aws:s3:::${S3_BUCKET}/AWSLogs/*",
            "Condition": {
                "StringEquals": {
                    "s3:x-amz-acl": "bucket-owner-full-control"
                }
            }
        },
        {
            "Sid": "AWSLogDeliveryAclCheck",
            "Effect": "Allow",
            "Principal": {
                "Service": "delivery.logs.amazonaws.com"
            },
            "Action": "s3:GetBucketAcl",
            "Resource": "arn:aws:s3:::${S3_BUCKET}"
        }
    ]
}
EOF

aws s3api put-bucket-policy --bucket "$S3_BUCKET" --policy file:///tmp/waf-bucket-policy.json
print_success "Applied S3 bucket policy for WAF logging"
rm /tmp/waf-bucket-policy.json

# Step 3: Create Firewall Manager WAF Policy
print_section "[3/8] Creating Firewall Manager WAF Policy"

print_info "Building WAF rule configuration for Firewall Manager..."

# Build WAF rule groups configuration for Firewall Manager
# Note: FMS uses a different format than direct WAF API
cat > /tmp/fms-waf-rules.json <<'EOF_WAF_RULES'
[
  {
    "ruleGroupArn": null,
    "overrideAction": {"type": "NONE"},
    "managedRuleGroupIdentifier": {
      "vendorName": "AWS",
      "managedRuleGroupName": "AWSManagedRulesCommonRuleSet"
    },
    "ruleGroupType": "ManagedRuleGroup",
    "excludeRules": []
  },
  {
    "ruleGroupArn": null,
    "overrideAction": {"type": "NONE"},
    "managedRuleGroupIdentifier": {
      "vendorName": "AWS",
      "managedRuleGroupName": "AWSManagedRulesKnownBadInputsRuleSet"
    },
    "ruleGroupType": "ManagedRuleGroup",
    "excludeRules": []
  }
]
EOF_WAF_RULES

# Build policy scope
POLICY_SCOPE='{'

if [ "$SCOPE_CHOICE" = "1" ]; then
    # All accounts - use empty maps to apply to all accounts in the organization
    INCLUDE_MAP='{}'
    EXCLUDE_MAP='{}'
elif [ "$SCOPE_CHOICE" = "2" ]; then
    # Specific OUs
    IFS=',' read -ra OUS_ARRAY <<< "$INCLUDE_OUS"
    INCLUDE_MAP='{"ORGUNIT":['
    for i in "${!OUS_ARRAY[@]}"; do
        if [ $i -gt 0 ]; then INCLUDE_MAP+=','; fi
        INCLUDE_MAP+="\"${OUS_ARRAY[$i]}\""
    done
    INCLUDE_MAP+=']}'

    if [ -n "$EXCLUDE_ACCOUNTS" ]; then
        IFS=',' read -ra EX_ACCOUNTS_ARRAY <<< "$EXCLUDE_ACCOUNTS"
        EXCLUDE_MAP='{"ACCOUNT":['
        for i in "${!EX_ACCOUNTS_ARRAY[@]}"; do
            if [ $i -gt 0 ]; then EXCLUDE_MAP+=','; fi
            EXCLUDE_MAP+="\"${EX_ACCOUNTS_ARRAY[$i]}\""
        done
        EXCLUDE_MAP+=']}'
    else
        EXCLUDE_MAP='{}'
    fi
elif [ "$SCOPE_CHOICE" = "3" ]; then
    # Specific accounts
    IFS=',' read -ra ACCOUNTS_ARRAY <<< "$INCLUDE_ACCOUNTS"
    INCLUDE_MAP='{"ACCOUNT":['
    for i in "${!ACCOUNTS_ARRAY[@]}"; do
        if [ $i -gt 0 ]; then INCLUDE_MAP+=','; fi
        INCLUDE_MAP+="\"${ACCOUNTS_ARRAY[$i]}\""
    done
    INCLUDE_MAP+=']}'

    if [ -n "$EXCLUDE_ACCOUNTS" ]; then
        IFS=',' read -ra EX_ACCOUNTS_ARRAY <<< "$EXCLUDE_ACCOUNTS"
        EXCLUDE_MAP='{"ACCOUNT":['
        for i in "${!EX_ACCOUNTS_ARRAY[@]}"; do
            if [ $i -gt 0 ]; then EXCLUDE_MAP+=','; fi
            EXCLUDE_MAP+="\"${EX_ACCOUNTS_ARRAY[$i]}\""
        done
        EXCLUDE_MAP+=']}'
    else
        EXCLUDE_MAP='{}'
    fi
fi

# Create managed service data
PRE_RULES=$(cat /tmp/fms-waf-rules.json | jq -c .)

cat > /tmp/fms-managed-service-data.json <<EOF
{
  "type": "WAFV2",
  "defaultAction": {"type": "ALLOW"},
  "preProcessRuleGroups": $PRE_RULES,
  "overrideCustomerWebACLAssociation": false,
  "loggingConfiguration": {
    "logDestinationConfigs": ["arn:aws:s3:::${S3_BUCKET}"]
  }
}
EOF

# Convert managed service data to a properly escaped JSON string
MANAGED_SERVICE_DATA=$(cat /tmp/fms-managed-service-data.json | jq -c . | jq -R .)

# Create Firewall Manager policy JSON
cat > /tmp/fms-policy.json <<EOF
{
  "PolicyName": "$POLICY_NAME",
  "SecurityServicePolicyData": {
    "Type": "WAFV2",
    "ManagedServiceData": $MANAGED_SERVICE_DATA
  },
  "ResourceType": "AWS::ElasticLoadBalancingV2::LoadBalancer",
  "ResourceTypeList": ["AWS::ElasticLoadBalancingV2::LoadBalancer"],
  "ResourceTags": [],
  "ExcludeResourceTags": false,
  "RemediationEnabled": $AUTO_REMEDIATE,
  "IncludeMap": $INCLUDE_MAP,
  "ExcludeMap": $EXCLUDE_MAP
}
EOF

# Check if policy already exists
EXISTING_POLICY=$(aws fms list-policies --region "$REGION" \
    --query "PolicyList[?PolicyName=='$POLICY_NAME'].PolicyId | [0]" --output text 2>/dev/null || echo "")

if [ -n "$EXISTING_POLICY" ] && [ "$EXISTING_POLICY" != "None" ]; then
    print_warning "Policy already exists: $POLICY_NAME (ID: $EXISTING_POLICY)"
    read -p "Update existing policy? (y/N): " UPDATE_POLICY

    if [[ "$UPDATE_POLICY" =~ ^[Yy]$ ]]; then
        POLICY_JSON=$(cat /tmp/fms-policy.json | jq -c .)
        aws fms put-policy --region "$REGION" \
            --policy "$POLICY_JSON" > /dev/null

        print_success "Updated Firewall Manager policy: $POLICY_NAME"
        POLICY_ID="$EXISTING_POLICY"
    else
        print_info "Keeping existing policy"
        POLICY_ID="$EXISTING_POLICY"
    fi
else
    # Create new policy
    POLICY_JSON=$(cat /tmp/fms-policy.json | jq -c .)
    POLICY_OUTPUT=$(aws fms put-policy --region "$REGION" \
        --policy "$POLICY_JSON")

    POLICY_ID=$(echo "$POLICY_OUTPUT" | jq -r '.Policy.PolicyId')
    print_success "Created Firewall Manager policy: $POLICY_NAME"
    echo "  Policy ID: $POLICY_ID"
fi

# Cleanup
rm -f /tmp/fms-policy.json /tmp/fms-managed-service-data.json /tmp/fms-waf-rules.json

print_info "Firewall Manager will now automatically:"
echo "  • Scan all in-scope accounts for Application Load Balancers"
echo "  • Create WAF Web ACLs with the configured rules"
if [ "$AUTO_REMEDIATE" = "true" ]; then
    echo "  • Automatically attach WAFs to non-compliant ALBs"
else
    echo "  • Report non-compliant ALBs (manual remediation required)"
fi

# Step 4: Firewall Manager will handle WAF associations automatically
print_info "Note: Firewall Manager will automatically create and associate WAF Web ACLs"
echo "  This may take several minutes. You can monitor progress in the FMS console."
echo ""

# Step 4: Create SQS Queue for S3 Event Notifications
print_section "[4/6] Creating SQS Queue for S3 Event Notifications"

SQS_QUEUE_NAME="aws-waf-logs-queue"

# Check if queue already exists
EXISTING_QUEUE=$(aws sqs get-queue-url --queue-name "$SQS_QUEUE_NAME" --region "$REGION" 2>/dev/null || echo "")

if [ -n "$EXISTING_QUEUE" ]; then
    QUEUE_URL=$(echo "$EXISTING_QUEUE" | grep -o '"QueueUrl": "[^"]*"' | sed 's/"QueueUrl": "\(.*\)"/\1/')
    print_success "SQS queue already exists: $SQS_QUEUE_NAME"
else
    # Create SQS queue
    QUEUE_URL=$(aws sqs create-queue \
        --queue-name "$SQS_QUEUE_NAME" \
        --region "$REGION" \
        --attributes '{"VisibilityTimeout":"910","MessageRetentionPeriod":"1209600"}' \
        --query 'QueueUrl' \
        --output text)

    print_success "Created SQS queue: $SQS_QUEUE_NAME"
fi

# Get queue ARN
QUEUE_ARN=$(aws sqs get-queue-attributes \
    --queue-url "$QUEUE_URL" \
    --attribute-names QueueArn \
    --region "$REGION" \
    --query 'Attributes.QueueArn' \
    --output text)

echo "  Queue URL: $QUEUE_URL"
echo "  Queue ARN: $QUEUE_ARN"

# Set SQS policy to allow S3 to send messages
cat > /tmp/sqs-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "s3.amazonaws.com"
      },
      "Action": "SQS:SendMessage",
      "Resource": "${QUEUE_ARN}",
      "Condition": {
        "StringEquals": {
          "aws:SourceAccount": "${ACCOUNT_ID}"
        },
        "ArnLike": {
          "aws:SourceArn": "arn:aws:s3:::${S3_BUCKET}"
        }
      }
    }
  ]
}
EOF

SQS_POLICY=$(cat /tmp/sqs-policy.json | jq -c .)

aws sqs set-queue-attributes \
    --queue-url "$QUEUE_URL" \
    --attributes "{\"Policy\":$(echo "$SQS_POLICY" | jq -R .)}" \
    --region "$REGION"

print_success "Applied SQS queue policy for S3 notifications"
rm /tmp/sqs-policy.json

# Step 5: Deploy Elastic Serverless Forwarder (via CloudFormation/SAM)
print_section "[5/6] Deploying Elastic Serverless Forwarder"

STACK_NAME="elastic-serverless-forwarder"
CONFIG_S3_KEY="elastic-forwarder/config.yaml"

# Create Elastic API Key secret in AWS Secrets Manager
print_info "Storing Elastic credentials in AWS Secrets Manager..."

SECRET_NAME="elastic-serverless-forwarder-secrets"

# Check if secret already exists
EXISTING_SECRET=$(aws secretsmanager describe-secret --secret-id "$SECRET_NAME" --region "$REGION" 2>/dev/null || echo "")

if [ -n "$EXISTING_SECRET" ]; then
    print_success "Secrets Manager secret already exists: $SECRET_NAME"

    # Update the secret value
    aws secretsmanager update-secret \
        --secret-id "$SECRET_NAME" \
        --secret-string "{\"elasticsearch\":{\"url\":\"${ELASTIC_ENDPOINT}\",\"api_key\":\"${ELASTIC_API_KEY}\"}}" \
        --region "$REGION" > /dev/null

    print_success "Updated Elastic credentials in Secrets Manager"
else
    # Create new secret
    aws secretsmanager create-secret \
        --name "$SECRET_NAME" \
        --description "Elastic Serverless Forwarder credentials" \
        --secret-string "{\"elasticsearch\":{\"url\":\"${ELASTIC_ENDPOINT}\",\"api_key\":\"${ELASTIC_API_KEY}\"}}" \
        --region "$REGION" > /dev/null

    print_success "Created Elastic credentials in Secrets Manager"
fi

SECRET_ARN=$(aws secretsmanager describe-secret --secret-id "$SECRET_NAME" --region "$REGION" --query 'ARN' --output text)
echo "  Secret ARN: $SECRET_ARN"

# Create forwarder configuration file
print_info "Creating forwarder configuration..."

cat > /tmp/forwarder-config.yaml <<EOF
inputs:
  - type: "s3-sqs"
    id: "${QUEUE_ARN}"
    outputs:
      - type: "elasticsearch"
        args:
          elasticsearch_url: "\${elasticsearch.url}"
          api_key: "\${elasticsearch.api_key}"
          es_datastream_name: "logs-aws.waf-default"
          batch_max_actions: 500
          batch_max_bytes: 10485760
EOF

# Upload configuration to S3
print_info "Uploading configuration to S3..."

aws s3 cp /tmp/forwarder-config.yaml "s3://${S3_BUCKET}/${CONFIG_S3_KEY}" --region "$REGION"

print_success "Uploaded forwarder configuration to s3://${S3_BUCKET}/${CONFIG_S3_KEY}"

rm /tmp/forwarder-config.yaml

# Deploy using CloudFormation with SAR (Serverless Application Repository)
print_info "Deploying Elastic Serverless Forwarder via CloudFormation..."

# Check if stack already exists
EXISTING_STACK=$(aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null || echo "")

if [ -n "$EXISTING_STACK" ]; then
    print_success "CloudFormation stack already exists: $STACK_NAME"

    print_info "Updating stack with new configuration..."

    # Update stack
    UPDATE_OUTPUT=$(aws cloudformation update-stack \
        --stack-name "$STACK_NAME" \
        --region "$REGION" \
        --use-previous-template \
        --parameters \
            ParameterKey=ElasticServerlessForwarderS3ConfigFile,ParameterValue="s3://${S3_BUCKET}/${CONFIG_S3_KEY}" \
            ParameterKey=ElasticServerlessForwarderSSMSecrets,ParameterValue="$SECRET_ARN" \
            ParameterKey=ElasticServerlessForwarderSQSEvents,ParameterValue="$QUEUE_ARN" \
        --capabilities CAPABILITY_IAM CAPABILITY_AUTO_EXPAND 2>&1 || echo "")

    if echo "$UPDATE_OUTPUT" | grep -q "No updates are to be performed"; then
        print_info "Stack is already up to date"
    elif echo "$UPDATE_OUTPUT" | grep -q "StackId"; then
        print_success "Stack update initiated"

        echo "Waiting for stack update to complete..."
        aws cloudformation wait stack-update-complete \
            --stack-name "$STACK_NAME" \
            --region "$REGION"

        print_success "Stack update completed"
    else
        print_warning "Stack update response: $UPDATE_OUTPUT"
    fi
else
    print_info "Creating new CloudFormation stack from SAR..."

    # Elastic Serverless Forwarder SAR Application ARN
    SAR_APP_ARN="arn:aws:serverlessrepo:eu-central-1:267093732750:applications/elastic-serverless-forwarder"

    print_info "Creating CloudFormation template from SAR application..."

    # Create CloudFormation template from SAR
    TEMPLATE_RESPONSE=$(aws serverlessrepo create-cloud-formation-template \
        --application-id "$SAR_APP_ARN" \
        --region eu-central-1 \
        --output json)

    TEMPLATE_ID=$(echo "$TEMPLATE_RESPONSE" | jq -r '.TemplateId')

    print_info "Template ID: $TEMPLATE_ID"
    print_info "Waiting for SAR template to be ready..."

    # Wait for template to be ready (poll until Status is ACTIVE)
    MAX_ATTEMPTS=30
    ATTEMPT=0
    while [ $ATTEMPT -lt $MAX_ATTEMPTS ]; do
        TEMPLATE_STATUS=$(aws serverlessrepo get-cloud-formation-template \
            --application-id "$SAR_APP_ARN" \
            --template-id "$TEMPLATE_ID" \
            --region eu-central-1 \
            --query 'Status' \
            --output text)

        if [ "$TEMPLATE_STATUS" = "ACTIVE" ]; then
            break
        elif [ "$TEMPLATE_STATUS" = "FAILED" ]; then
            print_error "SAR template creation failed"
            exit 1
        fi

        echo "  Template status: $TEMPLATE_STATUS (waiting...)"
        sleep 2
        ATTEMPT=$((ATTEMPT + 1))
    done

    if [ "$TEMPLATE_STATUS" != "ACTIVE" ]; then
        print_error "Timeout waiting for SAR template to be ready"
        exit 1
    fi

    # Get template URL
    TEMPLATE_URL=$(aws serverlessrepo get-cloud-formation-template \
        --application-id "$SAR_APP_ARN" \
        --template-id "$TEMPLATE_ID" \
        --region eu-central-1 \
        --query 'TemplateUrl' \
        --output text)

    print_success "SAR template ready: $TEMPLATE_URL"

    # Create stack from SAR template
    print_info "Creating CloudFormation stack..."
    aws cloudformation create-stack \
        --stack-name "$STACK_NAME" \
        --region "$REGION" \
        --template-url "$TEMPLATE_URL" \
        --parameters \
            ParameterKey=ElasticServerlessForwarderS3ConfigFile,ParameterValue="s3://${S3_BUCKET}/${CONFIG_S3_KEY}" \
            ParameterKey=ElasticServerlessForwarderSSMSecrets,ParameterValue="$SECRET_ARN" \
            ParameterKey=ElasticServerlessForwarderSQSEvents,ParameterValue="$QUEUE_ARN" \
        --capabilities CAPABILITY_IAM CAPABILITY_AUTO_EXPAND > /dev/null

    print_success "CloudFormation stack creation initiated"

    echo "Waiting for stack creation to complete (this may take 2-3 minutes)..."
    aws cloudformation wait stack-create-complete \
        --stack-name "$STACK_NAME" \
        --region "$REGION"

    print_success "CloudFormation stack created successfully"
fi

# Get Lambda function name from stack outputs
LAMBDA_NAME=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`ElasticServerlessForwarderArn`].OutputValue | [0]' \
    --output text | grep -o 'function:[^:]*' | cut -d':' -f2 || echo "ElasticServerlessForwarder")

LAMBDA_ARN=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`ElasticServerlessForwarderArn`].OutputValue | [0]' \
    --output text)

print_success "Elastic Serverless Forwarder deployed"
echo "  Lambda Function: $LAMBDA_NAME"
echo "  Lambda ARN: $LAMBDA_ARN"
echo "  CloudFormation Stack: $STACK_NAME"

# Step 6: Configure S3 → SQS Event Notifications
print_section "[6/6] Configuring S3 → SQS Event Notifications"

# Configure S3 to send notifications to SQS
print_info "Configuring S3 to send events to SQS..."

cat > /tmp/s3-notification.json <<EOF
{
  "QueueConfigurations": [
    {
      "Id": "WAFLogsToSQS",
      "QueueArn": "${QUEUE_ARN}",
      "Events": ["s3:ObjectCreated:*"],
      "Filter": {
        "Key": {
          "FilterRules": [
            {
              "Name": "prefix",
              "Value": "AWSLogs/"
            }
          ]
        }
      }
    }
  ]
}
EOF

# Validate the notification configuration JSON
if ! jq empty /tmp/s3-notification.json 2>/dev/null; then
    print_error "Invalid S3 notification configuration JSON"
    cat /tmp/s3-notification.json
    exit 1
fi

# Apply S3 notification configuration
S3_NOTIFY_OUTPUT=$(aws s3api put-bucket-notification-configuration \
    --bucket "$S3_BUCKET" \
    --notification-configuration file:///tmp/s3-notification.json 2>&1)

S3_NOTIFY_EXIT=$?
if [ $S3_NOTIFY_EXIT -eq 0 ]; then
    print_success "Configured S3 → SQS event notifications"
else
    print_error "Failed to configure S3 event notifications"
    echo ""
    echo "Error details:"
    echo "$S3_NOTIFY_OUTPUT"
    echo ""
    echo "Notification configuration:"
    cat /tmp/s3-notification.json
    rm /tmp/s3-notification.json
    exit 1
fi

rm /tmp/s3-notification.json

print_info "Note: CloudFormation automatically configured Lambda → SQS event source mapping"
print_success "Pipeline configured: S3 → SQS → Lambda → Elastic"

# Final Summary
print_section "Setup Complete!"

cat <<EOF
╔════════════════════════════════════════════════════════════╗
║   AWS Firewall Manager to Elastic - Successfully Configured!║
╚════════════════════════════════════════════════════════════╝

Architecture Flow:
  Firewall Manager → ALBs (Multi-Account) → WAF → S3 → SQS → Lambda → Elastic

Resources Created:
  ✓ Firewall Manager Administrator: $ACCOUNT_ID
  ✓ Organization: $ORG_ID
  ✓ FMS Policy: $POLICY_NAME (ID: $POLICY_ID)
  ✓ Policy Scope: $SCOPE_DESCRIPTION
  ✓ Auto-Remediation: $REMEDIATION_ENABLED
  ✓ Central S3 bucket: ${S3_BUCKET}
  ✓ SQS Queue: $SQS_QUEUE_NAME
  ✓ AWS Secrets Manager: $SECRET_NAME
  ✓ Elastic Serverless Forwarder (CloudFormation): $STACK_NAME
  ✓ Lambda Function: ${LAMBDA_NAME}
  ✓ Configuration: s3://${S3_BUCKET}/${CONFIG_S3_KEY}
  ✓ Event pipeline: S3 → SQS → Lambda configured

WAF Rules Deployed via Firewall Manager:
  • AWS Managed Rules - Common Rule Set (OWASP Top 10)
  • AWS Managed Rules - Known Bad Inputs

Note: Rate limiting rules require custom rule groups in Firewall Manager.
      These can be added via the FMS console after setup if needed.

What Happens Next:
  1. Firewall Manager scans all in-scope accounts
  2. Detects Application Load Balancers without WAF protection
EOF

if [ "$AUTO_REMEDIATE" = "true" ]; then
    cat <<EOF
  3. Automatically creates WAF Web ACLs and attaches them to ALBs
  4. New ALBs created in the future will be automatically protected
EOF
else
    cat <<EOF
  3. Reports non-compliant resources (manual remediation required)
  4. You'll need to manually review and remediate non-compliant ALBs
EOF
fi

cat <<EOF
  5. WAF logs flow to S3: s3://${S3_BUCKET}/AWSLogs/
  6. S3 sends event notifications to SQS queue
  7. Lambda polls SQS and processes WAF logs
  8. Logs are forwarded to Elastic
  9. View logs in Kibana under index: logs-aws.waf-default

Centralized Management Benefits:
  ✓ Consistent WAF policies across ALL accounts in organization
  ✓ Automatic protection for new ALBs
  ✓ Centralized compliance monitoring
  ✓ Policy updates apply organization-wide
  ✓ Prevent policy drift and unauthorized changes

Monitoring & Management:
  • Firewall Manager Console:
    https://console.aws.amazon.com/wafv2/fmsv2/policies?region=${REGION}

  • View Policy Compliance:
    aws fms get-compliance-detail --policy-id $POLICY_ID --member-account <ACCOUNT_ID> --region $REGION

  • List Non-Compliant Resources:
    aws fms list-compliance-status --policy-id $POLICY_ID --region $REGION

  • CloudWatch Logs (Lambda): /aws/lambda/${LAMBDA_NAME}
  • S3 Logs: s3://${S3_BUCKET}/AWSLogs/
  • SQS Queue: $SQS_QUEUE_NAME (Monitor queue depth and age)
  • SQS Queue URL: $QUEUE_URL
  • Elastic Index: logs-aws.waf-default

Testing:
  1. Wait 10-15 minutes for Firewall Manager to scan and remediate
  2. Check FMS console for compliance status
  3. Send requests to any protected ALB
  4. WAF logs appear in S3 within 5 minutes: s3://${S3_BUCKET}/AWSLogs/
  5. S3 sends notifications to SQS queue
  6. Verify SQS messages:
     aws sqs get-queue-attributes --queue-url $QUEUE_URL --attribute-names ApproximateNumberOfMessages
  7. Lambda automatically polls SQS and processes messages
  8. Check Lambda logs for processing:
     aws logs tail /aws/lambda/${LAMBDA_NAME} --follow
  9. Verify logs in Kibana Discover (index: logs-aws.waf-default)

Next Steps:
  1. Monitor compliance in Firewall Manager console
  2. Review and remediate any non-compliant resources
  3. Configure SNS notifications for policy violations (optional)
  4. Create additional FMS policies for other resource types if needed
  5. Set up AWS Config for continuous compliance monitoring

╚════════════════════════════════════════════════════════════╝
EOF

print_success "Firewall Manager centralized WAF management is now active!"
