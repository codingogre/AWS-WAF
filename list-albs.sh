#!/bin/bash
# List Application Load Balancers

set -e

GREEN='\033[0;32m'
NC='\033[0m'

usage() {
    echo "Usage: $0 --region REGION"
    exit 1
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --region)
            REGION="$2"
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

if [ -z "$REGION" ]; then
    print_error "Missing required argument: --region"
    usage
fi

echo "Application Load Balancers in $REGION"
echo "======================================"
echo ""

# Get all ALBs
ALBS=$(aws elbv2 describe-load-balancers \
  --region "$REGION" \
  --query 'LoadBalancers[?Type==`application`].[LoadBalancerName,LoadBalancerArn,DNSName,State.Code]' \
  --output text)

if [ -z "$ALBS" ]; then
    echo "No Application Load Balancers found in $REGION"
    exit 0
fi

while IFS=$'\t' read -r name arn dns_name state; do
    echo -e "${GREEN}Name:${NC} $name"
    echo "ARN:  $arn"
    echo "DNS:  $dns_name"
    echo "State: $state"

    # Check if WAF is already attached
    if WAF_ARN=$(aws wafv2 get-web-acl-for-resource --resource-arn "$arn" --region "$REGION" 2>/dev/null | grep -o '"ARN": "[^"]*"' | head -1 | sed 's/"ARN": "\(.*\)"/\1/'); then
        echo "WAF:  Attached - $WAF_ARN"
    else
        echo "WAF:  Not attached"
    fi

    echo "------------------------------------"
    echo ""
done <<< "$ALBS"
