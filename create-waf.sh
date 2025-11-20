#!/bin/bash
# Create AWS WAF Web ACL and attach to ALB

set -e

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_error() { echo -e "${RED}✗${NC} $1"; }
print_info() { echo "  $1"; }

usage() {
    echo "Usage: $0 --region REGION --alb-arn ARN --acl-name NAME"
    echo ""
    echo "Options:"
    echo "  --region     AWS region (required)"
    echo "  --alb-arn    Application Load Balancer ARN (required)"
    echo "  --acl-name   Web ACL name (optional, default: my-waf-acl)"
    echo "  -h, --help   Show this help"
    exit 1
}

ACL_NAME="my-waf-acl"

while [[ $# -gt 0 ]]; do
    case $1 in
        --region)
            REGION="$2"
            shift 2
            ;;
        --alb-arn)
            ALB_ARN="$2"
            shift 2
            ;;
        --acl-name)
            ACL_NAME="$2"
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

if [ -z "$REGION" ] || [ -z "$ALB_ARN" ]; then
    print_error "Missing required arguments"
    usage
fi

echo "Creating AWS WAF Web ACL"
echo "========================"
echo ""
echo "Configuration:"
echo "  Region:   $REGION"
echo "  ALB ARN:  $ALB_ARN"
echo "  ACL Name: $ACL_NAME"
echo ""

# Create Web ACL with AWS Managed Rules (for POC)
echo "[1/2] Creating Web ACL with basic AWS Managed Rules..."

cat > /tmp/waf-rules.json <<'EOF'
{
  "Name": "ACL_NAME_PLACEHOLDER",
  "Scope": "REGIONAL",
  "DefaultAction": {
    "Allow": {}
  },
  "Description": "WAF for POC - Basic AWS Managed Rules",
  "Rules": [
    {
      "Name": "AWSManagedRulesCommonRuleSet",
      "Priority": 1,
      "Statement": {
        "ManagedRuleGroupStatement": {
          "VendorName": "AWS",
          "Name": "AWSManagedRulesCommonRuleSet"
        }
      },
      "OverrideAction": {
        "None": {}
      },
      "VisibilityConfig": {
        "SampledRequestsEnabled": true,
        "CloudWatchMetricsEnabled": true,
        "MetricName": "AWSManagedRulesCommonRuleSetMetric"
      }
    },
    {
      "Name": "AWSManagedRulesKnownBadInputsRuleSet",
      "Priority": 2,
      "Statement": {
        "ManagedRuleGroupStatement": {
          "VendorName": "AWS",
          "Name": "AWSManagedRulesKnownBadInputsRuleSet"
        }
      },
      "OverrideAction": {
        "None": {}
      },
      "VisibilityConfig": {
        "SampledRequestsEnabled": true,
        "CloudWatchMetricsEnabled": true,
        "MetricName": "AWSManagedRulesKnownBadInputsRuleSetMetric"
      }
    }
  ],
  "VisibilityConfig": {
    "SampledRequestsEnabled": true,
    "CloudWatchMetricsEnabled": true,
    "MetricName": "ACL_NAME_PLACEHOLDER"
  }
}
EOF

# Replace placeholder with actual ACL name
sed -i.bak "s/ACL_NAME_PLACEHOLDER/${ACL_NAME}/g" /tmp/waf-rules.json
rm /tmp/waf-rules.json.bak

# Create the Web ACL
WEB_ACL_OUTPUT=$(aws wafv2 create-web-acl \
  --cli-input-json file:///tmp/waf-rules.json \
  --region "$REGION")

WEB_ACL_ARN=$(echo "$WEB_ACL_OUTPUT" | grep -o '"ARN": "[^"]*"' | head -1 | sed 's/"ARN": "\(.*\)"/\1/')
WEB_ACL_ID=$(echo "$WEB_ACL_OUTPUT" | grep -o '"Id": "[^"]*"' | head -1 | sed 's/"Id": "\(.*\)"/\1/')

print_success "Created Web ACL: $ACL_NAME"
print_info "ARN: $WEB_ACL_ARN"

rm /tmp/waf-rules.json

# Associate Web ACL with ALB
echo ""
echo "[2/2] Attaching Web ACL to ALB..."

# Wait for Web ACL to propagate
echo "Waiting for Web ACL to propagate..."
sleep 5

# Retry logic for association (AWS propagation can take a moment)
MAX_RETRIES=5
RETRY_COUNT=0
RETRY_DELAY=3

while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
  if aws wafv2 associate-web-acl \
    --web-acl-arn "$WEB_ACL_ARN" \
    --resource-arn "$ALB_ARN" \
    --region "$REGION" 2>/dev/null; then
    print_success "Attached Web ACL to ALB"
    break
  else
    RETRY_COUNT=$((RETRY_COUNT + 1))
    if [ $RETRY_COUNT -lt $MAX_RETRIES ]; then
      echo "Retry $RETRY_COUNT/$MAX_RETRIES - waiting ${RETRY_DELAY}s..."
      sleep $RETRY_DELAY
    else
      print_error "Failed to attach Web ACL after $MAX_RETRIES attempts"
      echo ""
      echo "The Web ACL was created successfully, but association failed."
      echo "You can manually associate it later with:"
      echo ""
      echo "aws wafv2 associate-web-acl \\"
      echo "  --web-acl-arn $WEB_ACL_ARN \\"
      echo "  --resource-arn $ALB_ARN \\"
      echo "  --region $REGION"
      exit 1
    fi
  fi
done

echo ""
echo "========================"
echo "✓ WAF Setup Complete!"
echo "========================"
echo ""
echo "Web ACL Details:"
echo "  Name: $ACL_NAME"
echo "  ARN:  $WEB_ACL_ARN"
echo "  ID:   $WEB_ACL_ID"
echo ""
echo "Rules Enabled (AWS Managed):"
echo "  - Common Rule Set (OWASP Top 10)"
echo "  - Known Bad Inputs"
echo ""
echo "Next Steps:"
echo "1. Test your application - traffic now goes through WAF"
echo "2. Run the logging setup:"
echo ""
echo "   ./setup.sh \\"
echo "     --region $REGION \\"
echo "     --web-acl-arn $WEB_ACL_ARN"
echo ""
