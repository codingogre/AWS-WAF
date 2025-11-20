#!/bin/bash
# List AWS WAF Web ACLs

set -e

GREEN='\033[0;32m'
NC='\033[0m'

usage() {
    echo "Usage: $0 --region REGION [--scope SCOPE]"
    echo ""
    echo "Options:"
    echo "  --region    AWS region (required)"
    echo "  --scope     REGIONAL or CLOUDFRONT (default: REGIONAL)"
    exit 1
}

SCOPE="REGIONAL"

while [[ $# -gt 0 ]]; do
    case $1 in
        --region)
            REGION="$2"
            shift 2
            ;;
        --scope)
            SCOPE="$2"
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
    echo "Error: --region is required"
    usage
fi

echo "Web ACLs in $REGION ($SCOPE)"
echo "===================================="
echo ""

# List Web ACLs
WEB_ACLS=$(aws wafv2 list-web-acls --scope "$SCOPE" --region "$REGION" --query 'WebACLs[].[Name,ARN,Id]' --output text)

if [ -z "$WEB_ACLS" ]; then
    echo "No Web ACLs found in $REGION ($SCOPE)"
    exit 0
fi

while IFS=$'\t' read -r name arn id; do
    echo -e "${GREEN}Name:${NC} $name"
    echo "ARN:  $arn"
    echo "ID:   $id"

    # Check if logging is enabled
    if aws wafv2 get-logging-configuration --resource-arn "$arn" --region "$REGION" >/dev/null 2>&1; then
        DEST=$(aws wafv2 get-logging-configuration --resource-arn "$arn" --region "$REGION" --query 'LoggingConfiguration.LogDestinationConfigs[0]' --output text)
        echo "Logging: Enabled"
        echo "Destination: $DEST"
    else
        echo "Logging: Disabled"
    fi

    echo "------------------------------------"
    echo ""
done <<< "$WEB_ACLS"
