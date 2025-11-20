#!/bin/bash
# Quick start script for AWS WAF to Elastic Integration
# Idempotent - can be run multiple times safely

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_info() { echo -e "${YELLOW}ℹ${NC} $1"; }

echo "AWS WAF to Elastic Integration - Quick Start"
echo "============================================"
echo ""

# Check AWS CLI
if ! command -v aws &> /dev/null; then
    echo "Error: AWS CLI is not installed"
    echo "Install from: https://aws.amazon.com/cli/"
    exit 1
fi

# Check AWS credentials
if ! aws sts get-caller-identity &> /dev/null; then
    echo "Error: AWS credentials not configured"
    echo "Run: aws configure"
    exit 1
fi

echo "✓ AWS CLI is configured"
echo ""

# List AWS regions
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
    ""|1) AWS_REGION="us-east-1" ;;
    2) AWS_REGION="us-east-2" ;;
    3) AWS_REGION="us-west-1" ;;
    4) AWS_REGION="us-west-2" ;;
    5) AWS_REGION="eu-west-1" ;;
    6) AWS_REGION="eu-west-2" ;;
    7) AWS_REGION="eu-central-1" ;;
    8) AWS_REGION="ap-southeast-1" ;;
    9) AWS_REGION="ap-southeast-2" ;;
    10) AWS_REGION="ap-northeast-1" ;;
    *)
        echo "Invalid selection, using default: us-east-1"
        AWS_REGION="us-east-1"
        ;;
esac

echo ""
echo "Selected region: $AWS_REGION"

# Check for existing Web ACLs
echo ""
echo "Checking for existing Web ACLs..."

EXISTING_ACLS=$(aws wafv2 list-web-acls --scope REGIONAL --region "$AWS_REGION" \
    --query 'WebACLs[].[Name,ARN]' --output text 2>/dev/null || true)

WEB_ACL_ARN=""
WEB_ACL_NAME=""

if [ -n "$EXISTING_ACLS" ]; then
    echo ""
    print_success "Found existing Web ACL(s)"

    # Store ACLs in array
    declare -a ACL_NAMES
    declare -a ACL_ARNS

    INDEX=1
    while IFS=$'\t' read -r name arn; do
        ACL_NAMES[$INDEX]="$name"
        ACL_ARNS[$INDEX]="$arn"
        echo "[$INDEX] $name"
        ((INDEX++))
    done <<< "$EXISTING_ACLS"

    TOTAL_ACLS=$((INDEX - 1))

    echo "[0] Create a new Web ACL"
    echo ""
    read -p "Select Web ACL number (0 to create new): " ACL_CHOICE

    if [ "$ACL_CHOICE" != "0" ]; then
        if [[ "$ACL_CHOICE" =~ ^[0-9]+$ ]] && [ "$ACL_CHOICE" -ge 1 ] && [ "$ACL_CHOICE" -le "$TOTAL_ACLS" ]; then
            WEB_ACL_ARN="${ACL_ARNS[$ACL_CHOICE]}"
            WEB_ACL_NAME="${ACL_NAMES[$ACL_CHOICE]}"
            echo ""
            print_success "Selected: $WEB_ACL_NAME"
        else
            echo "Invalid selection, will create new Web ACL"
        fi
    fi
fi

# Create Web ACL if needed
if [ -z "$WEB_ACL_ARN" ]; then
    echo ""
    echo "Creating new Web ACL..."
    echo ""

    # List ALBs
    echo "Fetching your Application Load Balancers..."
    echo ""

    ALBS=$(aws elbv2 describe-load-balancers \
      --region "$AWS_REGION" \
      --query 'LoadBalancers[?Type==`application`].[LoadBalancerName,LoadBalancerArn,DNSName]' \
      --output text)

    if [ -z "$ALBS" ]; then
        echo "Error: No Application Load Balancers found in $AWS_REGION"
        exit 1
    fi

    # Store ALBs in array
    declare -a ALB_NAMES
    declare -a ALB_ARNS
    declare -a ALB_DNS

    INDEX=1
    while IFS=$'\t' read -r name arn dns; do
        ALB_NAMES[$INDEX]="$name"
        ALB_ARNS[$INDEX]="$arn"
        ALB_DNS[$INDEX]="$dns"
        echo "[$INDEX] $name"
        echo "    DNS: $dns"
        echo ""
        ((INDEX++))
    done <<< "$ALBS"

    TOTAL_ALBS=$((INDEX - 1))

    echo ""
    read -p "Select ALB number (1-$TOTAL_ALBS): " ALB_CHOICE

    if [[ ! "$ALB_CHOICE" =~ ^[0-9]+$ ]] || [ "$ALB_CHOICE" -lt 1 ] || [ "$ALB_CHOICE" -gt "$TOTAL_ALBS" ]; then
        echo "Error: Invalid selection"
        exit 1
    fi

    ALB_ARN="${ALB_ARNS[$ALB_CHOICE]}"
    ALB_NAME="${ALB_NAMES[$ALB_CHOICE]}"

    echo ""
    echo "Selected: $ALB_NAME"

    # Get ACL name
    echo ""
    read -p "Enter a name for your Web ACL (default: ${ALB_NAME}-waf): " ACL_NAME
    ACL_NAME=${ACL_NAME:-${ALB_NAME}-waf}

    # Create WAF
    echo ""
    ./create-waf.sh \
        --region "$AWS_REGION" \
        --alb-arn "$ALB_ARN" \
        --acl-name "$ACL_NAME"

    # Get the newly created Web ACL ARN
    WEB_ACL_ARN=$(aws wafv2 list-web-acls --scope REGIONAL --region "$AWS_REGION" \
        --query "WebACLs[?Name=='$ACL_NAME'].ARN | [0]" --output text)
    WEB_ACL_NAME="$ACL_NAME"
fi

# Check if Web ACL is associated with an ALB
echo ""
echo "Checking Web ACL association..."

ASSOCIATED_RESOURCES=$(aws wafv2 list-resources-for-web-acl \
    --web-acl-arn "$WEB_ACL_ARN" \
    --region "$AWS_REGION" \
    --query 'ResourceArns' \
    --output text 2>/dev/null || true)

if [ -n "$ASSOCIATED_RESOURCES" ]; then
    print_success "Web ACL is associated with resource(s)"
else
    print_info "Web ACL not associated with any resources"
    echo ""
    read -p "Do you want to associate it with an ALB now? (y/N): " ASSOCIATE_NOW

    if [[ "$ASSOCIATE_NOW" =~ ^[Yy]$ ]]; then
        # List ALBs again
        echo ""
        echo "Fetching ALBs..."
        echo ""

        ALBS=$(aws elbv2 describe-load-balancers \
          --region "$AWS_REGION" \
          --query 'LoadBalancers[?Type==`application`].[LoadBalancerName,LoadBalancerArn]' \
          --output text)

        declare -a ALB_NAMES
        declare -a ALB_ARNS

        INDEX=1
        while IFS=$'\t' read -r name arn; do
            ALB_NAMES[$INDEX]="$name"
            ALB_ARNS[$INDEX]="$arn"
            echo "[$INDEX] $name"
            ((INDEX++))
        done <<< "$ALBS"

        TOTAL_ALBS=$((INDEX - 1))

        echo ""
        read -p "Select ALB number (1-$TOTAL_ALBS): " ALB_CHOICE

        if [[ "$ALB_CHOICE" =~ ^[0-9]+$ ]] && [ "$ALB_CHOICE" -ge 1 ] && [ "$ALB_CHOICE" -le "$TOTAL_ALBS" ]; then
            ALB_ARN="${ALB_ARNS[$ALB_CHOICE]}"

            echo ""
            echo "Associating Web ACL with ALB (retrying if needed)..."

            MAX_RETRIES=10
            RETRY_COUNT=0

            while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
                if aws wafv2 associate-web-acl \
                    --web-acl-arn "$WEB_ACL_ARN" \
                    --resource-arn "$ALB_ARN" \
                    --region "$AWS_REGION" 2>/dev/null; then
                    print_success "Successfully associated Web ACL with ALB"
                    break
                else
                    RETRY_COUNT=$((RETRY_COUNT + 1))
                    if [ $RETRY_COUNT -lt $MAX_RETRIES ]; then
                        echo "Attempt $RETRY_COUNT/$MAX_RETRIES failed - waiting 3s..."
                        sleep 3
                    else
                        echo "Failed to associate after $MAX_RETRIES attempts"
                        echo "You can retry this script later"
                        exit 1
                    fi
                fi
            done
        fi
    fi
fi

# Check if logging is already configured
echo ""
echo "Checking WAF logging configuration..."

LOGGING_CONFIG=$(aws wafv2 get-logging-configuration \
    --resource-arn "$WEB_ACL_ARN" \
    --region "$AWS_REGION" 2>/dev/null || true)

if [ -n "$LOGGING_CONFIG" ]; then
    print_success "WAF logging is already configured"
    EXISTING_DEST=$(echo "$LOGGING_CONFIG" | grep -o '"arn:aws:logs:[^"]*:log-group:aws-waf-logs-[^"]*"' | tr -d '"' || true)
    if [ -n "$EXISTING_DEST" ]; then
        echo "  Destination: $EXISTING_DEST"
    fi
    echo ""
    read -p "Do you want to reconfigure logging? (y/N): " RECONFIG

    if [[ ! "$RECONFIG" =~ ^[Yy]$ ]]; then
        echo ""
        echo "Skipping logging configuration."
        echo ""
        echo "============================================"
        echo "✓ Setup complete!"
        echo ""
        echo "Web ACL: $WEB_ACL_NAME"
        echo "ARN: $WEB_ACL_ARN"

        if [ -n "$EXISTING_DEST" ]; then
            echo ""
            echo "Configure Elastic AWS integration with:"
            echo "  Log Group ARN: $EXISTING_DEST"
            echo "  Region: $AWS_REGION"
        fi
        exit 0
    fi
fi

# Run logging setup
echo ""
echo "Setting up WAF logging to Elastic (CloudWatch Logs)..."
./setup.sh --region "$AWS_REGION" --web-acl-arn "$WEB_ACL_ARN"

# Verify
echo ""
read -p "Verify setup now? (y/N): " VERIFY

if [[ "$VERIFY" =~ ^[Yy]$ ]]; then
    echo ""
    ./verify.sh --region "$AWS_REGION" --web-acl-arn "$WEB_ACL_ARN"
fi

echo ""
echo "============================================"
echo "Done! Check the output above for Elastic configuration details."
echo ""
