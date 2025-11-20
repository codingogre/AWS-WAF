#!/bin/bash
# AWS WAF to Elastic Integration Setup Script
# Uses Elastic AWS Integration with CloudWatch Logs

set -e

# Colors for output
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Functions
print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_error() { echo -e "${RED}✗${NC} $1"; }
print_warning() { echo -e "${YELLOW}⚠${NC} $1"; }
print_info() { echo "  $1"; }

# Parse arguments
usage() {
    echo "Usage: $0 --region REGION --web-acl-arn ARN [--log-group-name NAME]"
    echo ""
    echo "Options:"
    echo "  --region          AWS region (required)"
    echo "  --web-acl-arn     Web ACL ARN (required)"
    echo "  --log-group-name  CloudWatch Log Group name (optional, auto-generated if not provided)"
    echo "  --role-name       IAM role name (optional, default: ElasticWAFLogsRole)"
    echo "  -h, --help        Show this help message"
    exit 1
}

LOG_GROUP_NAME=""
ROLE_NAME="ElasticWAFLogsRole"

while [[ $# -gt 0 ]]; do
    case $1 in
        --region)
            REGION="$2"
            shift 2
            ;;
        --web-acl-arn)
            WEB_ACL_ARN="$2"
            shift 2
            ;;
        --log-group-name)
            LOG_GROUP_NAME="$2"
            shift 2
            ;;
        --role-name)
            ROLE_NAME="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown option: $1"
            usage
            ;;
    esac
done

# Validate required arguments
if [ -z "$REGION" ] || [ -z "$WEB_ACL_ARN" ]; then
    print_error "Missing required arguments"
    usage
fi

# Get AWS account ID
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

# Extract Web ACL name from ARN for log group naming
WEB_ACL_NAME=$(echo "$WEB_ACL_ARN" | awk -F'/' '{print $(NF-1)}')

# Set log group name if not provided (must start with aws-waf-logs-)
if [ -z "$LOG_GROUP_NAME" ]; then
    LOG_GROUP_NAME="aws-waf-logs-${WEB_ACL_NAME}"
else
    # Ensure log group name starts with aws-waf-logs-
    if [[ ! "$LOG_GROUP_NAME" =~ ^aws-waf-logs- ]]; then
        LOG_GROUP_NAME="aws-waf-logs-${LOG_GROUP_NAME}"
    fi
fi

echo "AWS WAF to Elastic Integration Setup (CloudWatch Logs)"
echo "======================================================"
echo ""
echo "Configuration:"
echo "  Region:         $REGION"
echo "  Web ACL:        $WEB_ACL_ARN"
echo "  Log Group:      $LOG_GROUP_NAME"
echo "  IAM Role:       $ROLE_NAME"
echo "  Account ID:     $ACCOUNT_ID"
echo ""

# Step 1: Create CloudWatch Log Group
echo "[1/3] Creating CloudWatch Log Group..."

if aws logs describe-log-groups --log-group-name-prefix "$LOG_GROUP_NAME" --region "$REGION" \
    | grep -q "\"logGroupName\": \"$LOG_GROUP_NAME\""; then
    print_success "Log group already exists: $LOG_GROUP_NAME"
else
    aws logs create-log-group \
        --log-group-name "$LOG_GROUP_NAME" \
        --region "$REGION"
    print_success "Created log group: $LOG_GROUP_NAME"
fi

# Set retention (optional - 7 days for POC)
aws logs put-retention-policy \
    --log-group-name "$LOG_GROUP_NAME" \
    --retention-in-days 7 \
    --region "$REGION" 2>/dev/null || true

LOG_GROUP_ARN="arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${LOG_GROUP_NAME}"

# Step 2: Enable WAF logging to CloudWatch
echo ""
echo "[2/3] Enabling WAF logging to CloudWatch..."

cat > /tmp/waf-logging-config.json <<EOF
{
    "ResourceArn": "${WEB_ACL_ARN}",
    "LogDestinationConfigs": ["${LOG_GROUP_ARN}"]
}
EOF

if aws wafv2 put-logging-configuration \
    --logging-configuration file:///tmp/waf-logging-config.json \
    --region "$REGION" 2>/dev/null; then
    print_success "Enabled WAF logging to CloudWatch"
else
    print_warning "WAF logging may already be configured"
fi

rm /tmp/waf-logging-config.json

# Step 3: Create IAM role for Elastic
echo ""
echo "[3/3] Creating IAM role for Elastic..."

# Trust policy for Elastic to assume role
cat > /tmp/elastic-trust-policy.json <<EOF
{
    "Version": "2012-10-17",
    "Statement": [{
        "Effect": "Allow",
        "Principal": {
            "AWS": "arn:aws:iam::${ACCOUNT_ID}:root"
        },
        "Action": "sts:AssumeRole",
        "Condition": {
            "StringEquals": {
                "sts:ExternalId": "ELASTIC_EXTERNAL_ID_PLACEHOLDER"
            }
        }
    }]
}
EOF

# Policy for reading CloudWatch Logs
cat > /tmp/elastic-permissions-policy.json <<EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": [
                "logs:DescribeLogGroups",
                "logs:DescribeLogStreams",
                "logs:FilterLogEvents",
                "logs:GetLogEvents"
            ],
            "Resource": [
                "${LOG_GROUP_ARN}",
                "${LOG_GROUP_ARN}:*"
            ]
        }
    ]
}
EOF

# Create role
if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
    ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query 'Role.Arn' --output text)
    print_success "IAM role already exists: $ROLE_ARN"
else
    ROLE_ARN=$(aws iam create-role \
        --role-name "$ROLE_NAME" \
        --assume-role-policy-document file:///tmp/elastic-trust-policy.json \
        --description "Role for Elastic agent to access WAF logs in CloudWatch" \
        --query 'Role.Arn' \
        --output text)
    print_success "Created IAM role: $ROLE_ARN"
fi

# Attach inline policy
aws iam put-role-policy \
    --role-name "$ROLE_NAME" \
    --policy-name "ElasticCloudWatchAccess" \
    --policy-document file:///tmp/elastic-permissions-policy.json

print_success "Attached CloudWatch Logs access policy"

rm /tmp/elastic-trust-policy.json /tmp/elastic-permissions-policy.json

# Print Elastic configuration
echo ""
echo "======================================================"
echo "✓ Setup Complete!"
echo "======================================================"
echo ""
echo "ELASTIC AGENT CONFIGURATION"
echo "------------------------------------------------------"
echo ""
echo "1. In Kibana, go to: Fleet > Integrations > AWS"
echo ""
echo "2. Add AWS integration and select: 'Collect WAF logs from CloudWatch'"
echo ""
echo "3. Configure with these settings:"
echo ""
echo "   Log Group ARN:"
echo "     ${LOG_GROUP_ARN}"
echo ""
echo "   IAM Role ARN:"
echo "     ${ROLE_ARN}"
echo ""
echo "   Region:"
echo "     ${REGION}"
echo ""
echo "4. IMPORTANT: Update the IAM role trust policy with your Elastic External ID:"
echo ""
echo "   Get External ID from Elastic Fleet > AWS Integration setup"
echo ""
echo "   Then run:"
echo "   aws iam update-assume-role-policy \\"
echo "     --role-name ${ROLE_NAME} \\"
echo "     --policy-document '{"
echo "       \"Version\": \"2012-10-17\","
echo "       \"Statement\": [{"
echo "         \"Effect\": \"Allow\","
echo "         \"Principal\": {\"AWS\": \"arn:aws:iam::${ACCOUNT_ID}:root\"},"
echo "         \"Action\": \"sts:AssumeRole\","
echo "         \"Condition\": {"
echo "           \"StringEquals\": {\"sts:ExternalId\": \"YOUR_ELASTIC_EXTERNAL_ID\"}"
echo "         }"
echo "       }]"
echo "     }'"
echo ""
echo "5. WAF logs will appear in CloudWatch within 1-2 minutes"
echo ""
echo "6. Elastic will poll CloudWatch and ingest logs automatically"
echo ""
echo "======================================================"
