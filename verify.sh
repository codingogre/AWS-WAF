#!/bin/bash
# Verify AWS WAF to Elastic integration setup (CloudWatch Logs)

set -e

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_error() { echo -e "${RED}✗${NC} $1"; }
print_warning() { echo -e "${YELLOW}⚠${NC} $1"; }

usage() {
    echo "Usage: $0 --region REGION --web-acl-arn ARN"
    exit 1
}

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
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown option: $1"
            usage
            ;;
    esac
done

if [ -z "$REGION" ] || [ -z "$WEB_ACL_ARN" ]; then
    print_error "Missing required arguments"
    usage
fi

echo "Verifying AWS WAF to Elastic Integration (CloudWatch)"
echo "====================================================="
echo ""

# Check WAF logging
echo "[1/3] Checking WAF logging configuration..."

if ! LOGGING_CONFIG=$(aws wafv2 get-logging-configuration --resource-arn "$WEB_ACL_ARN" --region "$REGION" 2>/dev/null); then
    print_error "WAF logging is not enabled"
    echo "  Run ./setup.sh to enable logging"
    exit 1
fi

print_success "WAF logging is enabled"

LOG_GROUP_ARN=$(echo "$LOGGING_CONFIG" | grep -o '"arn:aws:logs:[^"]*:log-group:aws-waf-logs-[^"]*"' | tr -d '"')
LOG_GROUP_NAME=$(echo "$LOG_GROUP_ARN" | awk -F':' '{print $NF}')

echo "  Destination: $LOG_GROUP_ARN"

# Check CloudWatch Log Group
echo ""
echo "[2/3] Checking CloudWatch Log Group: $LOG_GROUP_NAME..."

if aws logs describe-log-groups --log-group-name-prefix "$LOG_GROUP_NAME" --region "$REGION" \
    | grep -q "\"logGroupName\": \"$LOG_GROUP_NAME\""; then
    print_success "Log group exists and is accessible"

    # Check for log streams (indicates logs are flowing)
    STREAM_COUNT=$(aws logs describe-log-streams \
        --log-group-name "$LOG_GROUP_NAME" \
        --region "$REGION" \
        --max-items 10 \
        --query 'length(logStreams)' \
        --output text 2>/dev/null || echo "0")

    if [ "$STREAM_COUNT" -gt 0 ]; then
        print_success "Found $STREAM_COUNT log stream(s)"

        # Show recent logs
        echo ""
        echo "Fetching recent log events..."

        LATEST_STREAM=$(aws logs describe-log-streams \
            --log-group-name "$LOG_GROUP_NAME" \
            --region "$REGION" \
            --order-by LastEventTime \
            --descending \
            --max-items 1 \
            --query 'logStreams[0].logStreamName' \
            --output text 2>/dev/null || true)

        if [ -n "$LATEST_STREAM" ] && [ "$LATEST_STREAM" != "None" ]; then
            echo "Latest stream: $LATEST_STREAM"
            echo ""

            RECENT_LOGS=$(aws logs get-log-events \
                --log-group-name "$LOG_GROUP_NAME" \
                --log-stream-name "$LATEST_STREAM" \
                --region "$REGION" \
                --limit 3 \
                --query 'events[*].message' \
                --output text 2>/dev/null || true)

            if [ -n "$RECENT_LOGS" ]; then
                echo "Sample log entries:"
                echo "$RECENT_LOGS" | head -3
            fi
        fi
    else
        print_warning "No log streams found yet"
        echo "  WAF logs may take 1-2 minutes to appear"
        echo "  Ensure traffic is hitting your WAF-protected resource"
    fi
else
    print_error "Cannot access CloudWatch Log Group"
fi

# Check IAM role
echo ""
echo "[3/3] Checking IAM role..."

if ROLE_INFO=$(aws iam get-role --role-name ElasticWAFLogsRole 2>/dev/null); then
    ROLE_ARN=$(echo "$ROLE_INFO" | grep -o '"Arn": "[^"]*"' | head -1 | sed 's/"Arn": "\(.*\)"/\1/')
    print_success "IAM role exists: $ROLE_ARN"

    # Check inline policies
    POLICIES=$(aws iam list-role-policies --role-name ElasticWAFLogsRole --query 'PolicyNames' --output text)
    if [ -n "$POLICIES" ]; then
        print_success "Role has inline policies: $POLICIES"
    else
        print_warning "Role has no inline policies"
    fi
else
    print_warning "IAM role 'ElasticWAFLogsRole' not found"
    echo "  You may need to create it for Elastic to access CloudWatch"
fi

echo ""
echo "====================================================="
echo "Verification complete!"
echo ""
echo "Next steps:"
echo "1. Configure Elastic AWS integration in Kibana"
echo "2. Use Log Group ARN: $LOG_GROUP_ARN"
echo "3. Use IAM Role ARN: $ROLE_ARN"
echo "4. Generate traffic to see logs appear in 1-2 minutes"
echo ""
