#!/bin/bash
# Comprehensive AWS Firewall Manager to Elastic Setup
# Architecture: Firewall Manager → Central S3 → Elastic Serverless Forwarder → Elastic
#
# Multi-account centralized WAF management with Elastic logging
# This script sets up EVERYTHING for production-grade WAF logging to Elastic
#
# Usage:
#   ./setup-production.sh           - Create all resources
#   ./setup-production.sh --delete  - Delete all resources
#   ./setup-production.sh -d        - Delete all resources (short form)

# Parse command line arguments
DELETE_MODE=false
if [ "$1" = "--delete" ] || [ "$1" = "-d" ]; then
    DELETE_MODE=true
fi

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

# Function to print all created resources
print_all_resources() {
    print_section "Created AWS Resources Summary"

    echo "The following AWS resources were created/configured:"
    echo ""

    # IAM Resources
    if aws iam get-role --role-name "AWSConfigRole" 2>/dev/null >/dev/null; then
        echo -e "${YELLOW}IAM Resources:${NC}"
        echo "  • Role: AWSConfigRole"

        # List attached policies
        ATTACHED_POLICIES=$(aws iam list-attached-role-policies --role-name "AWSConfigRole" 2>/dev/null | jq -r '.AttachedPolicies[].PolicyName' 2>/dev/null || true)
        if [ -n "$ATTACHED_POLICIES" ]; then
            echo "$ATTACHED_POLICIES" | while read POLICY_NAME; do
                if [ -n "$POLICY_NAME" ]; then
                    echo "    - Attached Policy: $POLICY_NAME"
                fi
            done
        fi
        echo ""
    fi

    # S3 Buckets
    S3_BUCKETS=$(aws s3 ls 2>/dev/null | grep -E "aws-waf-logs-|aws-config-bucket-" | awk '{print $3}' || true)
    if [ -n "$S3_BUCKETS" ]; then
        echo -e "${YELLOW}S3 Buckets:${NC}"
        echo "$S3_BUCKETS" | while read BUCKET; do
            if [ -n "$BUCKET" ]; then
                echo "  • s3://$BUCKET"
            fi
        done
        echo ""
    fi

    # AWS Config
    CONFIG_RECORDERS=$(aws configservice describe-configuration-recorders --region "$REGION" 2>/dev/null | jq -r '.ConfigurationRecorders[].name' 2>/dev/null || true)
    if [ -n "$CONFIG_RECORDERS" ]; then
        echo -e "${YELLOW}AWS Config:${NC}"
        echo "$CONFIG_RECORDERS" | while read RECORDER; do
            if [ -n "$RECORDER" ]; then
                echo "  • Configuration Recorder: $RECORDER"
            fi
        done

        CHANNELS=$(aws configservice describe-delivery-channels --region "$REGION" 2>/dev/null | jq -r '.DeliveryChannels[].name' 2>/dev/null || true)
        echo "$CHANNELS" | while read CHANNEL; do
            if [ -n "$CHANNEL" ]; then
                echo "  • Delivery Channel: $CHANNEL"
            fi
        done
        echo ""
    fi

    # Firewall Manager Policies
    FMS_POLICIES=$(aws fms list-policies --region "$REGION" 2>/dev/null | jq -r '.PolicyList[] | select(.PolicyName=="FMS-WAF-Policy") | "\(.PolicyId)|\(.PolicyName)"' 2>/dev/null || true)
    if [ -n "$FMS_POLICIES" ]; then
        echo -e "${YELLOW}AWS Firewall Manager:${NC}"
        echo "$FMS_POLICIES" | while IFS='|' read POLICY_ID POLICY_NAME; do
            if [ -n "$POLICY_ID" ]; then
                echo "  • Policy: $POLICY_NAME (ID: $POLICY_ID)"
            fi
        done
        echo ""
    fi

    # WAF Web ACLs
    WAF_ACLS=$(aws wafv2 list-web-acls --scope REGIONAL --region "$REGION" 2>/dev/null | jq -r '.WebACLs[] | select(.Name | contains("FMManagedWebACLV2")) | "\(.Name)|\(.ARN)"' 2>/dev/null || true)
    if [ -n "$WAF_ACLS" ]; then
        echo -e "${YELLOW}WAF Resources (managed by FMS):${NC}"
        echo "$WAF_ACLS" | while IFS='|' read NAME ARN; do
            if [ -n "$NAME" ]; then
                echo "  • Web ACL: $NAME"
            fi
        done
        echo ""
    fi

    # SQS Queues
    SQS_QUEUES=$(aws sqs list-queues --region "$REGION" 2>/dev/null | jq -r '.QueueUrls[]?' 2>/dev/null | grep -E 'aws-waf-logs|waf-logs' || true)
    if [ -n "$SQS_QUEUES" ]; then
        echo -e "${YELLOW}SQS Queues:${NC}"
        echo "$SQS_QUEUES" | while read QUEUE_URL; do
            if [ -n "$QUEUE_URL" ]; then
                QUEUE_NAME=$(echo "$QUEUE_URL" | awk -F'/' '{print $NF}')
                echo "  • Queue: $QUEUE_NAME"
                echo "    URL: $QUEUE_URL"
            fi
        done
        echo ""
    fi

    # Secrets Manager
    SECRETS=$(aws secretsmanager list-secrets --region "$REGION" 2>/dev/null | jq -r '.SecretList[] | select(.Name | contains("elastic-serverless-forwarder")) | .Name' 2>/dev/null || true)
    if [ -n "$SECRETS" ]; then
        echo -e "${YELLOW}AWS Secrets Manager:${NC}"
        echo "$SECRETS" | while read SECRET_NAME; do
            if [ -n "$SECRET_NAME" ]; then
                echo "  • Secret: $SECRET_NAME"
            fi
        done
        echo ""
    fi

    # CloudFormation Stacks
    CFN_STACKS=$(aws cloudformation list-stacks --region "$REGION" 2>/dev/null | jq -r '.StackSummaries[] | select(.StackName | contains("elastic-serverless-forwarder")) | select(.StackStatus!="DELETE_COMPLETE") | "\(.StackName)|\(.StackStatus)"' 2>/dev/null || true)
    if [ -n "$CFN_STACKS" ]; then
        echo -e "${YELLOW}CloudFormation Stacks:${NC}"
        echo "$CFN_STACKS" | while IFS='|' read STACK_NAME STATUS; do
            if [ -n "$STACK_NAME" ]; then
                echo "  • Stack: $STACK_NAME (Status: $STATUS)"
            fi
        done
        echo ""
    fi

    echo -e "${BLUE}To delete all these resources, run:${NC}"
    echo "  ./setup-production.sh --delete"
    echo ""
}

# Handle DELETE mode
if $DELETE_MODE; then
    # Set region and account for deletion
    REGION="${AWS_REGION:-us-east-1}"
    ACCOUNT_ID=$(aws sts get-caller-identity --query 'Account' --output text)

    # Resource tagging - must match what's used in creation
    SCRIPT_TAG_KEY="ManagedBy"
    SCRIPT_TAG_VALUE="FMS-WAF-Setup-Script"

    # Unique naming for Config resources
    CONFIG_RECORDER_NAME="FMS-WAF-ConfigRecorder"
    CONFIG_DELIVERY_CHANNEL_NAME="FMS-WAF-DeliveryChannel"

    echo ""
    echo "╔════════════════════════════════════════════════════════════╗"
    echo "║          AWS WAF Setup - COMPLETE CLEANUP                  ║"
    echo "║                                                            ║"
    echo "║  WARNING: This will delete ALL resources created by       ║"
    echo "║  setup-production.sh script                                ║"
    echo "╚════════════════════════════════════════════════════════════╝"
    echo ""

    print_warning "This will delete the following resources:"
    echo "  • Firewall Manager policies and Web ACLs"
    echo "  • CloudFormation stacks (Elastic Serverless Forwarder)"
    echo "  • CloudTrail trail (waf-api-audit-trail)"
    echo "  • SQS queues (WAF logs and CloudTrail)"
    echo "  • Secrets Manager secrets"
    echo "  • S3 buckets (WAF logs and Config)"
    echo "  • AWS Config recorder and delivery channel"
    echo "  • IAM roles and policies"
    echo ""

    read -p "Are you sure you want to proceed? Type 'DELETE' to confirm: " CONFIRM

    if [ "$CONFIRM" != "DELETE" ]; then
        echo "Aborted."
        exit 0
    fi

    # Step 1: Delete Firewall Manager Policies
    print_section "[1/10] Deleting Firewall Manager Policies"

    FMS_POLICIES=$(aws fms list-policies --region "$REGION" --query 'PolicyList[?PolicyName==`FMS-WAF-Policy`].PolicyId' --output text 2>/dev/null | tr '\t' '\n' | grep -v "^None$" | grep -v "^$" || true)

    if [ -n "$FMS_POLICIES" ]; then
        echo "$FMS_POLICIES" | while read POLICY_ID; do
            if [ -n "$POLICY_ID" ]; then
                print_info "Deleting FMS policy: $POLICY_ID"
                aws fms delete-policy --policy-id "$POLICY_ID" --region "$REGION" --delete-all-policy-resources 2>/dev/null || true
            fi
        done
        print_success "Firewall Manager policies deleted"
        echo "Waiting 30 seconds for FMS to clean up Web ACLs..."
        sleep 30
    else
        print_info "No FMS policies found"
    fi

    # Step 2: Delete CloudFormation Stacks
    print_section "[2/10] Deleting CloudFormation Stacks"

    CFN_STACKS=$(aws cloudformation list-stacks --region "$REGION" \
        --query 'StackSummaries[?contains(StackName, `elastic-serverless-forwarder`) && StackStatus!=`DELETE_COMPLETE`].StackName' \
        --output text 2>/dev/null || true)

    if [ -n "$CFN_STACKS" ]; then
        for STACK_NAME in $CFN_STACKS; do
            print_info "Deleting CloudFormation stack: $STACK_NAME"
            aws cloudformation delete-stack --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null || true
        done

        echo "Waiting for stack deletion..."
        for STACK_NAME in $CFN_STACKS; do
            aws cloudformation wait stack-delete-complete --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null || true
        done
        print_success "CloudFormation stacks deleted"
    else
        print_info "No CloudFormation stacks found"
    fi

    # Step 3: Delete CloudTrail Trail
    print_section "[3/10] Deleting CloudTrail Trail"

    TRAIL_NAME="waf-api-audit-trail"
    EXISTING_TRAIL=$(aws cloudtrail describe-trails --trail-name-list "$TRAIL_NAME" --region "$REGION" 2>/dev/null | jq -r '.trailList[0].Name // empty')

    if [ -n "$EXISTING_TRAIL" ]; then
        print_info "Stopping CloudTrail trail: $TRAIL_NAME"
        aws cloudtrail stop-logging --name "$TRAIL_NAME" --region "$REGION" 2>/dev/null || true

        print_info "Deleting CloudTrail trail: $TRAIL_NAME"
        aws cloudtrail delete-trail --name "$TRAIL_NAME" --region "$REGION" 2>/dev/null || true
        print_success "CloudTrail trail deleted"
    else
        print_info "No CloudTrail trail found: $TRAIL_NAME"
    fi

    # Step 4: Delete SQS Queues
    print_section "[4/10] Deleting SQS Queues"

    SQS_QUEUES=$(aws sqs list-queues --region "$REGION" 2>/dev/null | jq -r '.QueueUrls[]?' | grep -E 'aws-waf-logs|waf-logs|aws-cloudtrail-waf' || true)

    if [ -n "$SQS_QUEUES" ]; then
        echo "$SQS_QUEUES" | while read QUEUE_URL; do
            if [ -n "$QUEUE_URL" ]; then
                print_info "Deleting SQS queue: $QUEUE_URL"
                aws sqs delete-queue --queue-url "$QUEUE_URL" --region "$REGION" 2>/dev/null || true
            fi
        done
        print_success "SQS queues deleted"
    else
        print_info "No SQS queues found"
    fi

    # Step 5: Delete Secrets Manager Secrets
    print_section "[5/10] Deleting Secrets Manager Secrets"

    SECRETS=$(aws secretsmanager list-secrets --region "$REGION" \
        --query 'SecretList[?contains(Name, `elastic-serverless-forwarder`)].Name' \
        --output text 2>/dev/null || true)

    if [ -n "$SECRETS" ]; then
        for SECRET_NAME in $SECRETS; do
            print_info "Deleting secret: $SECRET_NAME"
            aws secretsmanager delete-secret \
                --secret-id "$SECRET_NAME" \
                --region "$REGION" \
                --force-delete-without-recovery 2>/dev/null || true
        done
        print_success "Secrets deleted"
    else
        print_info "No secrets found"
    fi

    # Step 5: Delete S3 Buckets (only those tagged by this script)
    print_section "[6/10] Deleting S3 Buckets"

    # Get all buckets and check for our tag
    ALL_BUCKETS=$(aws s3api list-buckets --query 'Buckets[].Name' --output text 2>/dev/null)
    TAGGED_BUCKETS=""

    for BUCKET in $ALL_BUCKETS; do
        # Check if bucket has our tag
        TAGS=$(aws s3api get-bucket-tagging --bucket "$BUCKET" 2>/dev/null | \
            jq -r ".TagSet[] | select(.Key==\"${SCRIPT_TAG_KEY}\" and .Value==\"${SCRIPT_TAG_VALUE}\") | .Key" 2>/dev/null || true)

        if [ "$TAGS" = "$SCRIPT_TAG_KEY" ]; then
            TAGGED_BUCKETS="$TAGGED_BUCKETS $BUCKET"
        fi
    done

    if [ -n "$TAGGED_BUCKETS" ]; then
        for BUCKET in $TAGGED_BUCKETS; do
            print_info "Removing S3 event notifications: $BUCKET"
            aws s3api put-bucket-notification-configuration \
                --bucket "$BUCKET" \
                --notification-configuration '{}' \
                --region "$REGION" 2>/dev/null || true

            print_info "Emptying and deleting bucket: $BUCKET"
            aws s3 rb "s3://${BUCKET}" --force --region "$REGION" 2>/dev/null || true
        done
        print_success "S3 buckets deleted"
    else
        print_info "No tagged S3 buckets found"
    fi

    # Step 7: Stop and Delete AWS Config (only our specific resources)
    print_section "[7/10] Deleting AWS Config"

    # Only delete the specific Config recorder created by this script
    if aws configservice describe-configuration-recorders --region "$REGION" \
        --configuration-recorder-names "$CONFIG_RECORDER_NAME" 2>/dev/null | grep -q "$CONFIG_RECORDER_NAME"; then

        print_info "Stopping Config recorder: $CONFIG_RECORDER_NAME"
        aws configservice stop-configuration-recorder \
            --configuration-recorder-name "$CONFIG_RECORDER_NAME" \
            --region "$REGION" 2>/dev/null || true

        print_info "Deleting Config recorder: $CONFIG_RECORDER_NAME"
        aws configservice delete-configuration-recorder \
            --configuration-recorder-name "$CONFIG_RECORDER_NAME" \
            --region "$REGION" 2>/dev/null || true

        print_success "Config recorder deleted"
    else
        print_info "Config recorder not found: $CONFIG_RECORDER_NAME"
    fi

    # Only delete the specific delivery channel created by this script
    if aws configservice describe-delivery-channels --region "$REGION" \
        --delivery-channel-names "$CONFIG_DELIVERY_CHANNEL_NAME" 2>/dev/null | grep -q "$CONFIG_DELIVERY_CHANNEL_NAME"; then

        print_info "Deleting delivery channel: $CONFIG_DELIVERY_CHANNEL_NAME"
        aws configservice delete-delivery-channel \
            --delivery-channel-name "$CONFIG_DELIVERY_CHANNEL_NAME" \
            --region "$REGION" 2>/dev/null || true

        print_success "Delivery channel deleted"
    else
        print_info "Delivery channel not found: $CONFIG_DELIVERY_CHANNEL_NAME"
    fi

    # Step 8: Delete IAM Roles and Policies (only those tagged by this script)
    print_section "[8/10] Deleting IAM Roles"

    # Check if AWSConfigRole exists and has our tag
    if aws iam get-role --role-name "AWSConfigRole" 2>/dev/null >/dev/null; then
        # Check for our tag
        HAS_TAG=$(aws iam list-role-tags --role-name "AWSConfigRole" 2>/dev/null | \
            jq -r ".Tags[] | select(.Key==\"${SCRIPT_TAG_KEY}\" and .Value==\"${SCRIPT_TAG_VALUE}\") | .Key" 2>/dev/null || true)

        if [ "$HAS_TAG" = "$SCRIPT_TAG_KEY" ]; then
            print_info "Deleting IAM role: AWSConfigRole"

            # Detach managed policies
            aws iam list-attached-role-policies --role-name "AWSConfigRole" 2>/dev/null | \
                jq -r '.AttachedPolicies[].PolicyArn' | while read POLICY_ARN; do
                if [ -n "$POLICY_ARN" ]; then
                    aws iam detach-role-policy --role-name "AWSConfigRole" --policy-arn "$POLICY_ARN" 2>/dev/null || true
                fi
            done

            # Delete inline policies
            aws iam list-role-policies --role-name "AWSConfigRole" 2>/dev/null | \
                jq -r '.PolicyNames[]' | while read POLICY_NAME; do
                if [ -n "$POLICY_NAME" ]; then
                    aws iam delete-role-policy --role-name "AWSConfigRole" --policy-name "$POLICY_NAME" 2>/dev/null || true
                fi
            done

            # Delete role
            aws iam delete-role --role-name "AWSConfigRole" 2>/dev/null || true
            print_success "IAM role deleted"
        else
            print_info "AWSConfigRole exists but was not created by this script (no tag) - skipping"
        fi
    else
        print_info "AWSConfigRole not found"
    fi

    # Step 9: Clean up any orphaned Web ACLs
    print_section "[9/10] Cleaning Up Orphaned Web ACLs"

    WAF_ACLS=$(aws wafv2 list-web-acls --scope REGIONAL --region "$REGION" 2>/dev/null | \
        jq -r '.WebACLs[] | select(.Name | contains("FMManagedWebACLV2")) | "\(.Name)|\(.Id)"' || true)

    if [ -n "$WAF_ACLS" ]; then
        echo "$WAF_ACLS" | while IFS='|' read NAME ID; do
            if [ -n "$NAME" ] && [ -n "$ID" ]; then
                print_info "Checking Web ACL: $NAME"

                # Check if managed by FMS
                MANAGED_BY_FMS=$(aws wafv2 get-web-acl --scope REGIONAL --region "$REGION" \
                    --name "$NAME" --id "$ID" 2>/dev/null | jq -r '.WebACL.ManagedByFirewallManager' || echo "false")

                if [ "$MANAGED_BY_FMS" = "false" ]; then
                    print_info "Deleting orphaned Web ACL: $NAME"
                    LOCK_TOKEN=$(aws wafv2 get-web-acl --scope REGIONAL --region "$REGION" \
                        --name "$NAME" --id "$ID" | jq -r '.LockToken')
                    aws wafv2 delete-web-acl --scope REGIONAL --region "$REGION" \
                        --name "$NAME" --id "$ID" --lock-token "$LOCK_TOKEN" 2>/dev/null || true
                fi
            fi
        done
        print_success "Orphaned Web ACLs cleaned"
    else
        print_info "No orphaned Web ACLs found"
    fi

    # Step 10: Delete Lambda Event Source Mappings for CloudTrail
    print_section "[10/10] Cleaning Up Lambda Event Source Mappings"

    # Find the Lambda function
    LAMBDA_FUNC=$(aws lambda list-functions --region "$REGION" \
        --query "Functions[?contains(FunctionName, 'elastic-serverless-forwar')].FunctionName" \
        --output text 2>/dev/null | head -1)

    if [ -n "$LAMBDA_FUNC" ]; then
        # Find CloudTrail event source mapping
        CT_MAPPING=$(aws lambda list-event-source-mappings \
            --function-name "$LAMBDA_FUNC" \
            --region "$REGION" \
            --query "EventSourceMappings[?contains(EventSourceArn, 'aws-cloudtrail-waf')].UUID" \
            --output text 2>/dev/null)

        if [ -n "$CT_MAPPING" ] && [ "$CT_MAPPING" != "None" ]; then
            print_info "Deleting CloudTrail Lambda event source mapping: $CT_MAPPING"
            aws lambda delete-event-source-mapping --uuid "$CT_MAPPING" --region "$REGION" 2>/dev/null || true
            print_success "Lambda event source mapping deleted"
        else
            print_info "No CloudTrail event source mapping found"
        fi
    else
        print_info "No Lambda function found"
    fi

    print_section "Cleanup Complete"

    print_success "All resources have been deleted"
    echo ""
    echo "Remaining resources (not deleted):"
    echo "  • AWS Organizations"
    echo "  • Firewall Manager administrator account"
    echo "  • Any resources not created by setup-production.sh"
    echo ""

    exit 0
fi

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

# Resource tagging - ALL resources created by this script will have these tags
SCRIPT_TAG_KEY="ManagedBy"
SCRIPT_TAG_VALUE="FMS-WAF-Setup-Script"
RESOURCE_TAGS="Key=${SCRIPT_TAG_KEY},Value=${SCRIPT_TAG_VALUE}"

# Unique naming for Config resources to avoid conflicts
CONFIG_RECORDER_NAME="FMS-WAF-ConfigRecorder"
CONFIG_DELIVERY_CHANNEL_NAME="FMS-WAF-DeliveryChannel"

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

echo ""
read -p "Elasticsearch URL (e.g., https://xxx.elastic-cloud.com:443 or https://your-es-host:9200): " ELASTIC_ENDPOINT
read -p "Elastic API Key: " -s ELASTIC_API_KEY
echo ""

# Ensure Elasticsearch URL includes port (required for Lambda connectivity)
if [[ "$ELASTIC_ENDPOINT" =~ ^https:// ]] && [[ ! "$ELASTIC_ENDPOINT" =~ :[0-9]+$ ]]; then
    ELASTIC_ENDPOINT="${ELASTIC_ENDPOINT}:443"
    print_info "Added default HTTPS port: $ELASTIC_ENDPOINT"
elif [[ "$ELASTIC_ENDPOINT" =~ ^http:// ]] && [[ ! "$ELASTIC_ENDPOINT" =~ :[0-9]+$ ]]; then
    ELASTIC_ENDPOINT="${ELASTIC_ENDPOINT}:9200"
    print_info "Added default HTTP port: $ELASTIC_ENDPOINT"
fi

# Summary
print_section "Configuration Summary"
echo "Organization:      $ORG_ID"
echo "Region:            $REGION"
echo "Admin Account:     $ACCOUNT_ID"
echo "Policy Name:       $POLICY_NAME"
echo "Policy Scope:      $SCOPE_DESCRIPTION"
echo "S3 Bucket:         $S3_BUCKET"
echo "Elasticsearch URL: $ELASTIC_ENDPOINT"
echo ""

read -p "Proceed with setup? (y/N): " CONFIRM
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
fi

# Step 1: Enable AWS Config (Required for Firewall Manager)
print_section "[1/9] Enabling AWS Config"

print_info "Checking if AWS Config is enabled..."

# Check if OUR specific configuration recorder exists
OUR_RECORDER=$(aws configservice describe-configuration-recorders --region "$REGION" \
    --configuration-recorder-names "$CONFIG_RECORDER_NAME" 2>/dev/null | \
    jq -r ".ConfigurationRecorders[] | select(.name==\"${CONFIG_RECORDER_NAME}\") | .name" || echo "")

# Check if ANY Config recorder exists
ANY_RECORDER=$(aws configservice describe-configuration-recorders --region "$REGION" 2>/dev/null | \
    jq -r '.ConfigurationRecorders | length' || echo "0")

if [ -n "$OUR_RECORDER" ]; then
    print_success "Our Config recorder is already enabled: $CONFIG_RECORDER_NAME"
elif [ "$ANY_RECORDER" != "0" ]; then
    print_success "AWS Config is already enabled (existing recorder found)"
    print_info "This script will use the existing Config setup"
else
    print_warning "AWS Config is not enabled - this is REQUIRED for Firewall Manager"
    echo ""
    echo "Setting up AWS Config..."

    # Create S3 bucket for Config
    CONFIG_BUCKET="aws-config-bucket-${ACCOUNT_ID}"

    if ! aws s3 ls "s3://${CONFIG_BUCKET}" 2>/dev/null; then
        if [ "$REGION" = "us-east-1" ]; then
            aws s3 mb "s3://${CONFIG_BUCKET}" --region "$REGION"
        else
            aws s3 mb "s3://${CONFIG_BUCKET}" --region "$REGION" \
                --create-bucket-configuration LocationConstraint="$REGION"
        fi

        # Tag the bucket
        aws s3api put-bucket-tagging --bucket "$CONFIG_BUCKET" \
            --tagging "TagSet=[{${RESOURCE_TAGS}}]"

        print_success "Created Config S3 bucket: $CONFIG_BUCKET"
    fi

    # Add bucket policy to allow AWS Config to write
    cat > /tmp/config-bucket-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AWSConfigBucketPermissionsCheck",
      "Effect": "Allow",
      "Principal": {
        "Service": "config.amazonaws.com"
      },
      "Action": "s3:GetBucketAcl",
      "Resource": "arn:aws:s3:::${CONFIG_BUCKET}"
    },
    {
      "Sid": "AWSConfigBucketExistenceCheck",
      "Effect": "Allow",
      "Principal": {
        "Service": "config.amazonaws.com"
      },
      "Action": "s3:ListBucket",
      "Resource": "arn:aws:s3:::${CONFIG_BUCKET}"
    },
    {
      "Sid": "AWSConfigBucketDelivery",
      "Effect": "Allow",
      "Principal": {
        "Service": "config.amazonaws.com"
      },
      "Action": "s3:PutObject",
      "Resource": "arn:aws:s3:::${CONFIG_BUCKET}/AWSLogs/${ACCOUNT_ID}/Config/*",
      "Condition": {
        "StringEquals": {
          "s3:x-amz-acl": "bucket-owner-full-control"
        }
      }
    }
  ]
}
EOF

    aws s3api put-bucket-policy \
        --bucket "$CONFIG_BUCKET" \
        --policy file:///tmp/config-bucket-policy.json

    rm /tmp/config-bucket-policy.json

    # Create IAM role for Config
    CONFIG_ROLE_NAME="AWSConfigRole"

    if ! aws iam get-role --role-name "$CONFIG_ROLE_NAME" 2>/dev/null; then
        # Create trust policy
        cat > /tmp/config-trust-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "config.amazonaws.com"
      },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

        aws iam create-role \
            --role-name "$CONFIG_ROLE_NAME" \
            --assume-role-policy-document file:///tmp/config-trust-policy.json \
            --tags "${RESOURCE_TAGS}" > /dev/null

        aws iam attach-role-policy \
            --role-name "$CONFIG_ROLE_NAME" \
            --policy-arn "arn:aws:iam::aws:policy/service-role/AWS_ConfigRole"

        # Add S3 permissions
        cat > /tmp/config-s3-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:GetBucketVersioning", "s3:PutObject", "s3:GetObject"],
      "Resource": ["arn:aws:s3:::${CONFIG_BUCKET}/*", "arn:aws:s3:::${CONFIG_BUCKET}"]
    }
  ]
}
EOF

        aws iam put-role-policy \
            --role-name "$CONFIG_ROLE_NAME" \
            --policy-name "ConfigS3Policy" \
            --policy-document file:///tmp/config-s3-policy.json

        rm /tmp/config-trust-policy.json /tmp/config-s3-policy.json

        print_success "Created IAM role: $CONFIG_ROLE_NAME"

        echo "Waiting for IAM role to propagate..."
        sleep 10
    fi

    CONFIG_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${CONFIG_ROLE_NAME}"

    # Create configuration recorder (only record ALBs to avoid CloudTrail permission issues)
    aws configservice put-configuration-recorder \
        --configuration-recorder name="$CONFIG_RECORDER_NAME",roleARN="$CONFIG_ROLE_ARN" \
        --recording-group resourceTypes="AWS::ElasticLoadBalancingV2::LoadBalancer" \
        --region "$REGION"

    # Create delivery channel
    aws configservice put-delivery-channel \
        --delivery-channel name="$CONFIG_DELIVERY_CHANNEL_NAME",s3BucketName="$CONFIG_BUCKET" \
        --region "$REGION"

    # Start the recorder
    aws configservice start-configuration-recorder \
        --configuration-recorder-name "$CONFIG_RECORDER_NAME" \
        --region "$REGION"

    print_success "AWS Config enabled and started"
fi

# Step 2: Set Firewall Manager Administrator
print_section "[2/9] Setting Firewall Manager Administrator Account"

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
print_section "[3/9] Creating Central S3 Bucket for WAF Logs"

if aws s3 ls "s3://${S3_BUCKET}" 2>/dev/null; then
    print_success "S3 bucket already exists: $S3_BUCKET"
else
    if [ "$REGION" = "us-east-1" ]; then
        aws s3 mb "s3://${S3_BUCKET}" --region "$REGION"
    else
        aws s3 mb "s3://${S3_BUCKET}" --region "$REGION" \
            --create-bucket-configuration LocationConstraint="$REGION"
    fi

    # Tag the bucket
    aws s3api put-bucket-tagging --bucket "$S3_BUCKET" \
        --tagging "TagSet=[{${RESOURCE_TAGS}}]"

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
print_section "[4/9] Creating Firewall Manager WAF Policy"

print_info "Building WAF rule configuration for Firewall Manager..."

# Build WAF rule groups configuration for Firewall Manager
# Note: FMS uses a different format than direct WAF API
cat > /tmp/fms-waf-rules.json <<'EOF_WAF_RULES'
[
  {
    "overrideAction": {"type": "NONE"},
    "managedRuleGroupIdentifier": {
      "vendorName": "AWS",
      "managedRuleGroupName": "AWSManagedRulesCommonRuleSet"
    },
    "ruleGroupType": "ManagedRuleGroup",
    "excludeRules": []
  },
  {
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
print_info "Building managed service data..."
PRE_RULES=$(cat /tmp/fms-waf-rules.json | jq -c . || echo "")

if [ -z "$PRE_RULES" ] || [ "$PRE_RULES" = "null" ]; then
    print_error "Failed to parse WAF rules JSON"
    echo "Check /tmp/fms-waf-rules.json for errors"
    exit 1
fi

cat > /tmp/fms-managed-service-data.json <<EOF
{
  "type": "WAFV2",
  "defaultAction": {"type": "ALLOW"},
  "preProcessRuleGroups": $PRE_RULES,
  "postProcessRuleGroups": [],
  "overrideCustomerWebACLAssociation": false,
  "loggingConfiguration": {
    "logDestinationConfigs": ["arn:aws:s3:::${S3_BUCKET}"],
    "redactedFields": []
  }
}
EOF

# Convert managed service data to a properly escaped JSON string
print_info "Preparing policy configuration..."
MANAGED_SERVICE_DATA=$(cat /tmp/fms-managed-service-data.json | jq -c . | jq -R . || echo "")

if [ -z "$MANAGED_SERVICE_DATA" ] || [ "$MANAGED_SERVICE_DATA" = "null" ]; then
    print_error "Failed to parse managed service data JSON"
    echo "Check /tmp/fms-managed-service-data.json for errors"
    exit 1
fi

# Create Firewall Manager policy JSON
cat > /tmp/fms-policy.json <<EOF
{
  "PolicyName": "$POLICY_NAME",
  "SecurityServicePolicyData": {
    "Type": "WAFV2",
    "ManagedServiceData": $MANAGED_SERVICE_DATA
  },
  "ResourceType": "ResourceTypeList",
  "ResourceTypeList": ["AWS::ElasticLoadBalancingV2::LoadBalancer"],
  "ResourceTags": [],
  "ExcludeResourceTags": false,
  "RemediationEnabled": true,
  "DeleteUnusedFMManagedResources": false,
  "IncludeMap": $INCLUDE_MAP,
  "ExcludeMap": $EXCLUDE_MAP
}
EOF

# Check if policy already exists (handle multiple policies with same name)
print_info "Checking for existing policies..."
EXISTING_POLICIES=$(aws fms list-policies --region "$REGION" \
    --query "PolicyList[?PolicyName=='$POLICY_NAME'].PolicyId" --output text 2>/dev/null | tr '\t' '\n' | grep -v "^None$" | grep -v "^$" || true)

# Count policies, handling empty results
if [ -z "$EXISTING_POLICIES" ]; then
    POLICY_COUNT=0
else
    POLICY_COUNT=$(echo "$EXISTING_POLICIES" | wc -l | tr -d ' ')
fi

if [ "$POLICY_COUNT" -gt 0 ] 2>/dev/null; then
    if [ "$POLICY_COUNT" -eq 1 ]; then
        EXISTING_POLICY=$(echo "$EXISTING_POLICIES" | head -1)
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
        print_error "Found $POLICY_COUNT duplicate policies with name: $POLICY_NAME"
        echo ""
        echo "Policy IDs:"
        echo "$EXISTING_POLICIES" | while read PID; do echo "  - $PID"; done
        echo ""
        echo "This should not happen. Delete all duplicate policies?"
        read -p "Delete ALL duplicates and create new? (y/N): " DELETE_DUPES

        if [[ "$DELETE_DUPES" =~ ^[Yy]$ ]]; then
            echo "Deleting all duplicate policies..."
            echo "$EXISTING_POLICIES" | while read PID; do
                echo "  Deleting: $PID"
                aws fms delete-policy --policy-id "$PID" --region "$REGION" --delete-all-policy-resources
            done
            print_success "Deleted all duplicates"
            echo "Waiting 30 seconds for cleanup..."
            sleep 30
            # Continue to create new policy
            POLICY_ID=""
        else
            print_error "Cannot proceed with duplicate policies. Aborted."
            exit 1
        fi
    fi
fi

if [ -z "$POLICY_ID" ]; then
    # Create new policy (no existing policy found or duplicates deleted)
    print_info "Validating policy JSON..."
    POLICY_JSON=$(cat /tmp/fms-policy.json | jq -c . 2>&1 || echo "")

    if [ -z "$POLICY_JSON" ] || [ "$POLICY_JSON" = "null" ]; then
        print_error "Failed to build policy JSON"
        echo "Check /tmp/fms-policy.json for errors"
        if [ -f /tmp/fms-policy.json ]; then
            echo "Contents:"
            cat /tmp/fms-policy.json
        fi
        exit 1
    fi

    print_info "Creating Firewall Manager policy..."
    POLICY_OUTPUT=$(aws fms put-policy --region "$REGION" --policy "$POLICY_JSON" 2>&1)

    if [ $? -ne 0 ]; then
        print_error "Failed to create FMS policy"
        echo "Error details:"
        echo "$POLICY_OUTPUT"
        exit 1
    fi

    POLICY_ID=$(echo "$POLICY_OUTPUT" | jq -r '.Policy.PolicyId')

    if [ -z "$POLICY_ID" ] || [ "$POLICY_ID" = "null" ]; then
        print_error "Policy created but ID not returned"
        echo "Output:"
        echo "$POLICY_OUTPUT"
        exit 1
    fi

    print_success "Created Firewall Manager policy: $POLICY_NAME"
    echo "  Policy ID: $POLICY_ID"
fi

# Cleanup
rm -f /tmp/fms-policy.json /tmp/fms-managed-service-data.json /tmp/fms-waf-rules.json

print_info "Firewall Manager will now automatically:"
echo "  • Scan all in-scope accounts for Application Load Balancers"
echo "  • Create WAF Web ACLs with the configured rules"
echo "  • Automatically attach WAFs to non-compliant ALBs"

# Step 4: Firewall Manager will handle WAF associations automatically
print_info "Note: Firewall Manager will automatically create and associate WAF Web ACLs"
echo "  This may take several minutes. You can monitor progress in the FMS console."
echo ""

# Step 4: Create SQS Queue for S3 Event Notifications
print_section "[5/9] Creating SQS Queue for S3 Event Notifications"

SQS_QUEUE_NAME="aws-waf-logs-queue"

# Check if queue already exists
EXISTING_QUEUE=$(aws sqs get-queue-url --queue-name "$SQS_QUEUE_NAME" --region "$REGION" 2>/dev/null || echo "")

if [ -n "$EXISTING_QUEUE" ]; then
    QUEUE_URL=$(echo "$EXISTING_QUEUE" | grep -o '"QueueUrl": "[^"]*"' | sed 's/"QueueUrl": "\(.*\)"/\1/' || true)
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
print_section "[6/9] Deploying Elastic Serverless Forwarder"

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
    # Note: Elastic Serverless Forwarder requires FLAT JSON structure (no nested keys)
    aws secretsmanager update-secret \
        --secret-id "$SECRET_NAME" \
        --secret-string "{\"url\":\"${ELASTIC_ENDPOINT}\",\"api_key\":\"${ELASTIC_API_KEY}\"}" \
        --region "$REGION" > /dev/null

    print_success "Updated Elastic credentials in Secrets Manager"
else
    # Create new secret
    # Note: Elastic Serverless Forwarder requires FLAT JSON structure (no nested keys)
    aws secretsmanager create-secret \
        --name "$SECRET_NAME" \
        --description "Elastic Serverless Forwarder credentials" \
        --secret-string "{\"url\":\"${ELASTIC_ENDPOINT}\",\"api_key\":\"${ELASTIC_API_KEY}\"}" \
        --region "$REGION" > /dev/null

    print_success "Created Elastic credentials in Secrets Manager"
fi

SECRET_ARN=$(aws secretsmanager describe-secret --secret-id "$SECRET_NAME" --region "$REGION" --query 'ARN' --output text)
echo "  Secret ARN: $SECRET_ARN"

# Create forwarder configuration file
# Note: The Elastic Serverless Forwarder uses AWS Secrets Manager ARN format
# for secret references, NOT shell variable syntax like ${var}
# Format: arn:aws:secretsmanager:region:account:secret:name-suffix:json.key
print_info "Creating forwarder configuration..."

cat > /tmp/forwarder-config.yaml <<EOF
inputs:
  - type: "s3-sqs"
    id: "${QUEUE_ARN}"
    outputs:
      - type: "elasticsearch"
        args:
          elasticsearch_url: "${SECRET_ARN}:url"
          api_key: "${SECRET_ARN}:api_key"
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

    TEMPLATE_ID=$(echo "$TEMPLATE_RESPONSE" | jq -r '.TemplateId' || echo "")

    if [ -z "$TEMPLATE_ID" ] || [ "$TEMPLATE_ID" = "null" ]; then
        print_error "Failed to get template ID"
        echo "Response:"
        echo "$TEMPLATE_RESPONSE"
        exit 1
    fi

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

# Grant Lambda permission to read WAF logs from S3
# The SAR template only grants access to the config file, not the WAF logs
print_info "Granting Lambda S3 read permissions for WAF logs..."

LAMBDA_ROLE_ARN=$(aws lambda get-function-configuration \
    --function-name "$LAMBDA_ARN" \
    --region "$REGION" \
    --query 'Role' \
    --output text)

LAMBDA_ROLE_NAME=$(echo "$LAMBDA_ROLE_ARN" | sed 's|.*/||')

# Get existing policy and add S3 read permissions
EXISTING_POLICY_NAME=$(aws iam list-role-policies \
    --role-name "$LAMBDA_ROLE_NAME" \
    --query 'PolicyNames[0]' \
    --output text 2>/dev/null || echo "")

if [ -n "$EXISTING_POLICY_NAME" ] && [ "$EXISTING_POLICY_NAME" != "None" ]; then
    # Get existing policy
    EXISTING_POLICY=$(aws iam get-role-policy \
        --role-name "$LAMBDA_ROLE_NAME" \
        --policy-name "$EXISTING_POLICY_NAME" \
        --query 'PolicyDocument' \
        --output json)

    # Check if S3 bucket-wide access already exists
    if echo "$EXISTING_POLICY" | grep -q "arn:aws:s3:::${S3_BUCKET}/\*"; then
        print_success "Lambda already has S3 read permissions for WAF logs"
    else
        # Add S3 read permissions for the entire bucket (WAF logs)
        UPDATED_POLICY=$(echo "$EXISTING_POLICY" | jq --arg bucket "arn:aws:s3:::${S3_BUCKET}/*" '.Statement += [{
            "Action": ["s3:GetObject", "s3:HeadObject"],
            "Resource": $bucket,
            "Effect": "Allow"
        }]')

        aws iam put-role-policy \
            --role-name "$LAMBDA_ROLE_NAME" \
            --policy-name "$EXISTING_POLICY_NAME" \
            --policy-document "$UPDATED_POLICY"

        print_success "Added S3 read permissions for WAF logs bucket"
    fi
else
    # Create new inline policy for S3 access
    cat > /tmp/lambda-s3-policy.json <<EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Action": ["s3:GetObject", "s3:HeadObject"],
            "Resource": "arn:aws:s3:::${S3_BUCKET}/*",
            "Effect": "Allow"
        }
    ]
}
EOF

    aws iam put-role-policy \
        --role-name "$LAMBDA_ROLE_NAME" \
        --policy-name "waf-logs-s3-access" \
        --policy-document file:///tmp/lambda-s3-policy.json

    rm /tmp/lambda-s3-policy.json
    print_success "Created S3 read policy for WAF logs bucket"
fi

# Step 6: Configure S3 → SQS Event Notifications
print_section "[7/9] Configuring S3 → SQS Event Notifications"

# Configure S3 to send notifications to SQS
print_info "Configuring S3 to send events to SQS..."

# Firewall Manager uses the policy ID as the S3 prefix for WAF logging
# The log path is: s3://bucket/{POLICY_ID}/AWSLogs/...
print_info "Using FMS policy ID as S3 prefix: ${POLICY_ID}"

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
              "Value": "${POLICY_ID}/AWSLogs/"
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

# Step 8: Setup CloudTrail for WAF API Audit Events
print_section "[8/9] Setting Up CloudTrail for WAF API Audit"

TRAIL_NAME="waf-api-audit-trail"
CLOUDTRAIL_QUEUE_NAME="aws-cloudtrail-waf-events-queue"

print_info "Creating CloudTrail trail for WAF management API events..."

# Update bucket policy to allow CloudTrail
print_info "Updating S3 bucket policy for CloudTrail..."

cat > /tmp/bucket-policy.json <<EOF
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
        },
        {
            "Sid": "AWSCloudTrailAclCheck",
            "Effect": "Allow",
            "Principal": {
                "Service": "cloudtrail.amazonaws.com"
            },
            "Action": "s3:GetBucketAcl",
            "Resource": "arn:aws:s3:::${S3_BUCKET}",
            "Condition": {
                "StringEquals": {
                    "AWS:SourceArn": "arn:aws:cloudtrail:${REGION}:${ACCOUNT_ID}:trail/${TRAIL_NAME}"
                }
            }
        },
        {
            "Sid": "AWSCloudTrailWrite",
            "Effect": "Allow",
            "Principal": {
                "Service": "cloudtrail.amazonaws.com"
            },
            "Action": "s3:PutObject",
            "Resource": "arn:aws:s3:::${S3_BUCKET}/cloudtrail/AWSLogs/${ACCOUNT_ID}/*",
            "Condition": {
                "StringEquals": {
                    "s3:x-amz-acl": "bucket-owner-full-control",
                    "AWS:SourceArn": "arn:aws:cloudtrail:${REGION}:${ACCOUNT_ID}:trail/${TRAIL_NAME}"
                }
            }
        }
    ]
}
EOF

aws s3api put-bucket-policy --bucket "$S3_BUCKET" --policy file:///tmp/bucket-policy.json
rm /tmp/bucket-policy.json
print_success "Updated S3 bucket policy for CloudTrail"

# Check if trail already exists
EXISTING_TRAIL=$(aws cloudtrail describe-trails --trail-name-list "$TRAIL_NAME" --region "$REGION" 2>/dev/null | jq -r '.trailList[0].Name // empty')

if [ -n "$EXISTING_TRAIL" ]; then
    print_success "CloudTrail trail already exists: $TRAIL_NAME"
else
    print_info "Creating CloudTrail trail..."
    aws cloudtrail create-trail \
        --name "$TRAIL_NAME" \
        --s3-bucket-name "$S3_BUCKET" \
        --s3-key-prefix "cloudtrail" \
        --is-multi-region-trail \
        --region "$REGION" > /dev/null

    print_success "Created CloudTrail trail: $TRAIL_NAME"
fi

# Configure event selectors for write-only management events
print_info "Configuring event selectors (write-only management events)..."
aws cloudtrail put-event-selectors \
    --trail-name "$TRAIL_NAME" \
    --region "$REGION" \
    --event-selectors '[{"ReadWriteType":"WriteOnly","IncludeManagementEvents":true,"DataResources":[]}]' > /dev/null

# Start the trail
aws cloudtrail start-logging --name "$TRAIL_NAME" --region "$REGION" 2>/dev/null || true
print_success "CloudTrail trail configured and started"

# Create SQS queue for CloudTrail events
print_info "Creating SQS queue for CloudTrail events..."

EXISTING_CT_QUEUE=$(aws sqs get-queue-url --queue-name "$CLOUDTRAIL_QUEUE_NAME" --region "$REGION" 2>/dev/null | jq -r '.QueueUrl // empty')

if [ -n "$EXISTING_CT_QUEUE" ]; then
    CLOUDTRAIL_QUEUE_URL="$EXISTING_CT_QUEUE"
    print_success "SQS queue already exists: $CLOUDTRAIL_QUEUE_NAME"
else
    CLOUDTRAIL_QUEUE_URL=$(aws sqs create-queue \
        --queue-name "$CLOUDTRAIL_QUEUE_NAME" \
        --region "$REGION" \
        --attributes '{"VisibilityTimeout":"910","MessageRetentionPeriod":"1209600"}' \
        --query 'QueueUrl' \
        --output text)
    print_success "Created SQS queue: $CLOUDTRAIL_QUEUE_NAME"
fi

CLOUDTRAIL_QUEUE_ARN=$(aws sqs get-queue-attributes \
    --queue-url "$CLOUDTRAIL_QUEUE_URL" \
    --attribute-names QueueArn \
    --region "$REGION" \
    --query 'Attributes.QueueArn' \
    --output text)

echo "  Queue ARN: $CLOUDTRAIL_QUEUE_ARN"

# Set SQS policy to allow S3 to send messages
cat > /tmp/cloudtrail-sqs-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "s3.amazonaws.com"
      },
      "Action": "SQS:SendMessage",
      "Resource": "${CLOUDTRAIL_QUEUE_ARN}",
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

CT_SQS_POLICY=$(cat /tmp/cloudtrail-sqs-policy.json | jq -c .)

aws sqs set-queue-attributes \
    --queue-url "$CLOUDTRAIL_QUEUE_URL" \
    --attributes "{\"Policy\":$(echo "$CT_SQS_POLICY" | jq -R .)}" \
    --region "$REGION"

rm /tmp/cloudtrail-sqs-policy.json
print_success "Configured SQS queue policy for S3 notifications"

# Step 9: Update S3 Notifications and Forwarder Config for CloudTrail
print_section "[9/9] Configuring CloudTrail Event Pipeline"

# Update S3 notification to include both WAF logs AND CloudTrail
print_info "Updating S3 event notifications to include CloudTrail..."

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
              "Value": "${POLICY_ID}/AWSLogs/"
            }
          ]
        }
      }
    },
    {
      "Id": "CloudTrailToSQS",
      "QueueArn": "${CLOUDTRAIL_QUEUE_ARN}",
      "Events": ["s3:ObjectCreated:*"],
      "Filter": {
        "Key": {
          "FilterRules": [
            {
              "Name": "prefix",
              "Value": "cloudtrail/AWSLogs/"
            }
          ]
        }
      }
    }
  ]
}
EOF

aws s3api put-bucket-notification-configuration \
    --bucket "$S3_BUCKET" \
    --notification-configuration file:///tmp/s3-notification.json \
    --region "$REGION"

rm /tmp/s3-notification.json
print_success "Updated S3 event notifications for WAF logs and CloudTrail"

# Add Lambda event source mapping for CloudTrail queue
print_info "Adding Lambda event source mapping for CloudTrail queue..."

EXISTING_CT_MAPPING=$(aws lambda list-event-source-mappings \
    --function-name "$LAMBDA_ARN" \
    --event-source-arn "$CLOUDTRAIL_QUEUE_ARN" \
    --region "$REGION" \
    --query 'EventSourceMappings[0].UUID' \
    --output text 2>/dev/null)

if [ -n "$EXISTING_CT_MAPPING" ] && [ "$EXISTING_CT_MAPPING" != "None" ]; then
    print_success "Lambda event source mapping already exists"
else
    aws lambda create-event-source-mapping \
        --function-name "$LAMBDA_ARN" \
        --event-source-arn "$CLOUDTRAIL_QUEUE_ARN" \
        --batch-size 10 \
        --region "$REGION" > /dev/null

    print_success "Created Lambda event source mapping for CloudTrail queue"
fi

# Update forwarder config to include CloudTrail input
print_info "Updating forwarder configuration with CloudTrail input..."

cat > /tmp/forwarder-config.yaml <<EOF
inputs:
  - type: "s3-sqs"
    id: "${QUEUE_ARN}"
    outputs:
      - type: "elasticsearch"
        args:
          elasticsearch_url: "${SECRET_ARN}:url"
          api_key: "${SECRET_ARN}:api_key"
          es_datastream_name: "logs-aws.waf-default"
          batch_max_actions: 500
          batch_max_bytes: 10485760
  - type: "s3-sqs"
    id: "${CLOUDTRAIL_QUEUE_ARN}"
    outputs:
      - type: "elasticsearch"
        args:
          elasticsearch_url: "${SECRET_ARN}:url"
          api_key: "${SECRET_ARN}:api_key"
          es_datastream_name: "logs-aws.cloudtrail-default"
          batch_max_actions: 500
          batch_max_bytes: 10485760
EOF

aws s3 cp /tmp/forwarder-config.yaml "s3://${S3_BUCKET}/${CONFIG_S3_KEY}" --region "$REGION" > /dev/null
rm /tmp/forwarder-config.yaml

print_success "Updated forwarder configuration with CloudTrail input"
print_success "CloudTrail pipeline configured: CloudTrail → S3 → SQS → Lambda → Elastic"

# Final Summary
print_section "Setup Complete!"

cat <<EOF
╔════════════════════════════════════════════════════════════╗
║   AWS Firewall Manager to Elastic - Successfully Configured!║
╚════════════════════════════════════════════════════════════╝

Architecture Flows:
  WAF Logs:    Firewall Manager → ALBs → WAF → S3 → SQS → Lambda → Elastic
  Audit Logs:  CloudTrail → S3 → SQS → Lambda → Elastic

Resources Created:
  ✓ Firewall Manager Administrator: $ACCOUNT_ID
  ✓ Organization: $ORG_ID
  ✓ FMS Policy: $POLICY_NAME (ID: $POLICY_ID)
  ✓ Policy Scope: $SCOPE_DESCRIPTION
  ✓ Central S3 bucket: ${S3_BUCKET}
  ✓ WAF Logs SQS Queue: $SQS_QUEUE_NAME
  ✓ CloudTrail SQS Queue: $CLOUDTRAIL_QUEUE_NAME
  ✓ CloudTrail Trail: $TRAIL_NAME
  ✓ AWS Secrets Manager: $SECRET_NAME
  ✓ Elastic Serverless Forwarder (CloudFormation): $STACK_NAME
  ✓ Lambda Function: ${LAMBDA_NAME}
  ✓ Configuration: s3://${S3_BUCKET}/${CONFIG_S3_KEY}
  ✓ WAF logs pipeline: S3 → SQS → Lambda configured
  ✓ CloudTrail pipeline: S3 → SQS → Lambda configured

WAF Rules Deployed via Firewall Manager:
  • AWS Managed Rules - Common Rule Set (OWASP Top 10)
  • AWS Managed Rules - Known Bad Inputs

CloudTrail Auditing:
  • Captures write-only management events (create, update, delete)
  • Monitors WAF and Firewall Manager API calls
  • Detects: DeleteWebACL, DeleteRule, UpdateWebACL, etc.

Note: Rate limiting rules require custom rule groups in Firewall Manager.
      These can be added via the FMS console after setup if needed.

What Happens Next:
  1. Firewall Manager scans all in-scope accounts
  2. Detects Application Load Balancers without WAF protection
  3. Automatically creates WAF Web ACLs and attaches them to ALBs
  4. New ALBs created in the future will be automatically protected
EOF

cat <<EOF
  5. WAF logs flow to S3: s3://${S3_BUCKET}/${POLICY_ID}/AWSLogs/
  6. CloudTrail logs flow to S3: s3://${S3_BUCKET}/cloudtrail/AWSLogs/
  7. S3 sends event notifications to respective SQS queues
  8. Lambda polls SQS and processes logs
  9. Logs are forwarded to Elastic
  10. View WAF logs in Kibana: logs-aws.waf-default
  11. View CloudTrail logs in Kibana: logs-aws.cloudtrail-default

Centralized Management Benefits:
  ✓ Consistent WAF policies across ALL accounts in organization
  ✓ Automatic protection for new ALBs
  ✓ Centralized compliance monitoring
  ✓ Policy updates apply organization-wide
  ✓ Prevent policy drift and unauthorized changes
  ✓ Audit trail for WAF configuration changes

Monitoring & Management:
  • Firewall Manager Console:
    https://console.aws.amazon.com/wafv2/fmsv2/policies?region=${REGION}

  • CloudTrail Console:
    https://console.aws.amazon.com/cloudtrail/home?region=${REGION}

  • View Policy Compliance:
    aws fms get-compliance-detail --policy-id $POLICY_ID --member-account <ACCOUNT_ID> --region $REGION

  • List Non-Compliant Resources:
    aws fms list-compliance-status --policy-id $POLICY_ID --region $REGION

  • CloudWatch Logs (Lambda): /aws/lambda/${LAMBDA_NAME}
  • WAF Logs S3 Path: s3://${S3_BUCKET}/${POLICY_ID}/AWSLogs/
  • CloudTrail S3 Path: s3://${S3_BUCKET}/cloudtrail/AWSLogs/
  • WAF SQS Queue: $SQS_QUEUE_NAME
  • CloudTrail SQS Queue: $CLOUDTRAIL_QUEUE_NAME
  • Elastic Indexes: logs-aws.waf-default, logs-aws.cloudtrail-default

Testing:
  1. Wait 10-15 minutes for Firewall Manager to scan and remediate
  2. Check FMS console for compliance status
  3. Send requests to any protected ALB
  4. WAF logs appear in S3 within 5 minutes
  5. CloudTrail logs appear within 15 minutes
  6. Verify SQS messages:
     aws sqs get-queue-attributes --queue-url $QUEUE_URL --attribute-names ApproximateNumberOfMessages
     aws sqs get-queue-attributes --queue-url $CLOUDTRAIL_QUEUE_URL --attribute-names ApproximateNumberOfMessages
  7. Lambda automatically polls SQS and processes messages
  8. Check Lambda logs for processing:
     aws logs tail /aws/lambda/${LAMBDA_NAME} --follow
  9. Verify logs in Kibana Discover

Next Steps:
  1. Monitor compliance in Firewall Manager console
  2. Review and remediate any non-compliant resources
  3. Configure SNS notifications for policy violations (optional)
  4. Create additional FMS policies for other resource types if needed
  5. Set up AWS Config for continuous compliance monitoring

╚════════════════════════════════════════════════════════════╝
EOF

print_success "Firewall Manager centralized WAF management is now active!"

# Final Resource Summary
print_section "Complete AWS Resources Summary"

echo "The following AWS resources were created/configured:"
echo ""

# IAM Resources
echo -e "${YELLOW}IAM Resources:${NC}"
if aws iam get-role --role-name "AWSConfigRole" 2>/dev/null > /dev/null; then
    echo "  • IAM Role: AWSConfigRole"
    echo "    - Attached Policies:"
    aws iam list-attached-role-policies --role-name "AWSConfigRole" 2>/dev/null | \
        jq -r '.AttachedPolicies[] | "      \u2022 \(.PolicyName) (\(.PolicyArn))"' || true
    echo "    - Inline Policies:"
    aws iam list-role-policies --role-name "AWSConfigRole" 2>/dev/null | \
        jq -r '.PolicyNames[] | "      \u2022 \(.)"' || true
fi
echo ""

# S3 Buckets
echo -e "${YELLOW}S3 Buckets:${NC}"
aws s3 ls | grep -E "aws-waf-logs-|aws-config-bucket-" | awk '{print "  • s3://" $3}' || echo "  None found"
echo ""

# AWS Config
echo -e "${YELLOW}AWS Config:${NC}"
CONFIG_REC=$(aws configservice describe-configuration-recorders --region "$REGION" 2>/dev/null | jq -r '.ConfigurationRecorders[0].name // "None"')
if [ "$CONFIG_REC" != "None" ]; then
    echo "  • Configuration Recorder: $CONFIG_REC"
    CONFIG_STATUS=$(aws configservice describe-configuration-recorder-status --region "$REGION" 2>/dev/null | \
        jq -r '.ConfigurationRecordersStatus[0] | "    Status: \(.recording) | Last: \(.lastStatus)"')
    echo "$CONFIG_STATUS"
    DELIVERY_CH=$(aws configservice describe-delivery-channels --region "$REGION" 2>/dev/null | \
        jq -r '.DeliveryChannels[0].name // "None"')
    echo "  • Delivery Channel: $DELIVERY_CH"
else
    echo "  None configured"
fi
echo ""

# Firewall Manager
echo -e "${YELLOW}AWS Firewall Manager:${NC}"
FMS_ADMIN=$(aws fms get-admin-account --region "$REGION" 2>/dev/null | jq -r '.AdminAccount // "None"')
echo "  • Administrator Account: $FMS_ADMIN"
FMS_POLICIES=$(aws fms list-policies --region "$REGION" 2>/dev/null | \
    jq -r '.PolicyList[] | select(.PolicyName=="FMS-WAF-Policy") | "  \u2022 Policy: \(.PolicyName) (ID: \(.PolicyId))\n    Status: \(.PolicyStatus) | Remediation: \(.RemediationEnabled)"')
if [ -n "$FMS_POLICIES" ]; then
    echo "$FMS_POLICIES"
else
    echo "  • No FMS policies found"
fi
echo ""

# WAF Web ACLs
echo -e "${YELLOW}WAF Web ACLs (managed by FMS):${NC}"
WAF_LIST=$(aws wafv2 list-web-acls --scope REGIONAL --region "$REGION" 2>/dev/null | \
    jq -r '.WebACLs[] | "  \u2022 \(.Name) (ID: \(.Id))"')
if [ -n "$WAF_LIST" ]; then
    echo "$WAF_LIST"
    # Show rule counts
    aws wafv2 list-web-acls --scope REGIONAL --region "$REGION" 2>/dev/null | \
        jq -r '.WebACLs[] | "\(.Name)|\(.Id)"' | while IFS='|' read NAME ID; do
        RULE_COUNT=$(aws wafv2 get-web-acl --scope REGIONAL --region "$REGION" \
            --name "$NAME" --id "$ID" 2>/dev/null | jq -r '.WebACL.Rules | length')
        echo "    Rules: $RULE_COUNT"
    done
else
    echo "  None found (may still be creating)"
fi
echo ""

# SQS Queues
echo -e "${YELLOW}SQS Queues:${NC}"
SQS_LIST=$(aws sqs list-queues --region "$REGION" 2>/dev/null | jq -r '.QueueUrls[]?' | grep -E 'aws-waf-logs|waf-logs' || true)
if [ -n "$SQS_LIST" ]; then
    echo "$SQS_LIST" | while read QUEUE_URL; do
        QUEUE_NAME=$(basename "$QUEUE_URL")
        QUEUE_ARN=$(aws sqs get-queue-attributes --queue-url "$QUEUE_URL" --attribute-names QueueArn --region "$REGION" 2>/dev/null | jq -r '.Attributes.QueueArn' || echo "unknown")
        echo "  • $QUEUE_NAME"
        echo "    URL: $QUEUE_URL"
        echo "    ARN: $QUEUE_ARN"
    done
else
    echo "  None found"
fi
echo ""

# Secrets Manager
echo -e "${YELLOW}AWS Secrets Manager:${NC}"
SECRETS_LIST=$(aws secretsmanager list-secrets --region "$REGION" 2>/dev/null | \
    jq -r '.SecretList[] | select(.Name | contains("elastic-serverless-forwarder")) | "  \u2022 \(.Name)\n    ARN: \(.ARN)"')
if [ -n "$SECRETS_LIST" ]; then
    echo "$SECRETS_LIST"
else
    echo "  None found"
fi
echo ""

# CloudFormation Stacks
echo -e "${YELLOW}CloudFormation Stacks:${NC}"
CFN_LIST=$(aws cloudformation list-stacks --region "$REGION" 2>/dev/null | \
    jq -r '.StackSummaries[] | select(.StackName | contains("elastic-serverless-forwarder")) | select(.StackStatus!="DELETE_COMPLETE") | "  \u2022 \(.StackName)\n    Status: \(.StackStatus)\n    Created: \(.CreationTime)"')
if [ -n "$CFN_LIST" ]; then
    echo "$CFN_LIST"
    # Get Lambda function from stack
    STACK_NAME=$(aws cloudformation list-stacks --region "$REGION" 2>/dev/null | \
        jq -r '.StackSummaries[] | select(.StackName | contains("elastic-serverless-forwarder")) | select(.StackStatus!="DELETE_COMPLETE") | .StackName' | head -1)
    if [ -n "$STACK_NAME" ]; then
        LAMBDA_ARN=$(aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null | \
            jq -r '.Stacks[0].Outputs[]? | select(.OutputKey=="ElasticServerlessForwarderArn") | .OutputValue')
        if [ -n "$LAMBDA_ARN" ]; then
            echo "    Lambda Function: $(echo "$LAMBDA_ARN" | grep -o 'function:[^:]*' | cut -d':' -f2)"
        fi
    fi
else
    echo "  None found"
fi
echo ""

# S3 Event Notifications
echo -e "${YELLOW}S3 Event Notifications:${NC}"
WAF_BUCKET="aws-waf-logs-${ACCOUNT_ID}"
if aws s3 ls "s3://${WAF_BUCKET}" 2>/dev/null > /dev/null; then
    NOTIF_CONFIG=$(aws s3api get-bucket-notification-configuration --bucket "$WAF_BUCKET" --region "$REGION" 2>/dev/null | \
        jq -r '.QueueConfigurations[]? | "  \u2022 Event: \(.Events[] // "N/A") → SQS\n    Queue: \(.QueueArn)"')
    if [ -n "$NOTIF_CONFIG" ]; then
        echo "$NOTIF_CONFIG"
    else
        echo "  None configured"
    fi
else
    echo "  WAF bucket not found"
fi
echo ""

print_section "Cleanup Instructions"

echo "To delete ALL resources created by this script, run:"
echo ""
echo -e "  ${GREEN}./setup-production.sh --delete${NC}"
echo ""
echo "This will remove:"
echo "  • All Firewall Manager policies and Web ACLs"
echo "  • CloudFormation stacks and Lambda functions"
echo "  • SQS queues and Secrets"
echo "  • S3 buckets (WAF logs and Config)"
echo "  • AWS Config recorder"
echo "  • IAM roles"
echo ""

