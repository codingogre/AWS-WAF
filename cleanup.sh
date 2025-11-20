#!/bin/bash
# Comprehensive Cleanup Script for AWS Firewall Manager to Elastic Integration
# Removes ALL resources created by setup-production.sh
#
# Resources cleaned up:
# - Firewall Manager policies
# - CloudFormation stacks (Elastic Serverless Forwarder)
# - SQS queues
# - S3 buckets and configurations
# - AWS Secrets Manager secrets
# - S3 event notifications
# - WAF Web ACLs (created by Firewall Manager)
# - Optionally: Firewall Manager administrator disassociation

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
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
echo "║   AWS Firewall Manager to Elastic - Cleanup               ║"
echo "║   DANGER: This removes ALL production resources!          ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo ""

print_warning "This script removes ALL resources created by setup-production.sh"
print_warning "Including multi-account Firewall Manager policies!"
echo ""

# Get current account info
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo "Current Account: $ACCOUNT_ID"
echo ""

# Select Region
print_section "Select AWS Region"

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

print_success "Selected region: $REGION"

# Scan for resources
print_section "Scanning for Resources"

# 1. Check Firewall Manager Policies
print_info "Scanning for Firewall Manager policies..."

FMS_POLICIES=$(aws fms list-policies --region "$REGION" --query 'PolicyList[*].[PolicyName,PolicyId,ResourceType]' --output text 2>/dev/null || echo "")

declare -a FMS_POLICY_NAMES
declare -a FMS_POLICY_IDS

INDEX=1
if [ -n "$FMS_POLICIES" ]; then
    while IFS=$'\t' read -r name id resource_type; do
        FMS_POLICY_NAMES[$INDEX]="$name"
        FMS_POLICY_IDS[$INDEX]="$id"

        echo "  [$INDEX] $name (ID: $id)"
        echo "      Resource Type: $resource_type"
        ((INDEX++))
    done <<< "$FMS_POLICIES"
fi

TOTAL_FMS_POLICIES=$((INDEX - 1))

if [ $TOTAL_FMS_POLICIES -eq 0 ]; then
    print_info "No Firewall Manager policies found"
else
    print_success "Found $TOTAL_FMS_POLICIES Firewall Manager policy/policies"
fi

# 2. Check CloudFormation Stacks
print_info "Scanning for CloudFormation stacks..."

CFN_STACKS=$(aws cloudformation list-stacks --region "$REGION" \
    --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE \
    --query 'StackSummaries[?contains(StackName, `elastic-serverless-forwarder`) || contains(StackName, `ElasticServerlessForwarder`)].[StackName,StackStatus]' \
    --output text 2>/dev/null || echo "")

declare -a CFN_STACK_NAMES

INDEX=1
if [ -n "$CFN_STACKS" ]; then
    while IFS=$'\t' read -r stack_name status; do
        CFN_STACK_NAMES[$INDEX]="$stack_name"

        echo "  [$INDEX] $stack_name"
        echo "      Status: $status"
        ((INDEX++))
    done <<< "$CFN_STACKS"
fi

TOTAL_CFN_STACKS=$((INDEX - 1))

if [ $TOTAL_CFN_STACKS -eq 0 ]; then
    print_info "No CloudFormation stacks found"
else
    print_success "Found $TOTAL_CFN_STACKS CloudFormation stack(s)"
fi

# 3. Check SQS Queues
print_info "Scanning for SQS queues..."

SQS_QUEUES=$(aws sqs list-queues --region "$REGION" --query 'QueueUrls[*]' --output text 2>/dev/null | grep -E 'aws-waf-logs|waf-logs' || echo "")

declare -a SQS_QUEUE_URLS

INDEX=1
if [ -n "$SQS_QUEUES" ]; then
    for queue_url in $SQS_QUEUES; do
        QUEUE_NAME=$(basename "$queue_url")

        QUEUE_ATTRS=$(aws sqs get-queue-attributes --queue-url "$queue_url" --attribute-names ApproximateNumberOfMessages --region "$REGION" --query 'Attributes.ApproximateNumberOfMessages' --output text 2>/dev/null || echo "0")

        SQS_QUEUE_URLS[$INDEX]="$queue_url"

        echo "  [$INDEX] $QUEUE_NAME"
        echo "      Messages: $QUEUE_ATTRS"
        echo "      URL: $queue_url"
        ((INDEX++))
    done
fi

TOTAL_SQS_QUEUES=$((INDEX - 1))

if [ $TOTAL_SQS_QUEUES -eq 0 ]; then
    print_info "No SQS queues found"
else
    print_success "Found $TOTAL_SQS_QUEUES SQS queue(s)"
fi

# 4. Check S3 Buckets
print_info "Scanning for S3 buckets..."

ALL_BUCKETS=$(aws s3 ls | grep "aws-waf-logs-" | awk '{print $3}' || echo "")

declare -a S3_BUCKETS

INDEX=1
if [ -n "$ALL_BUCKETS" ]; then
    while read -r bucket; do
        [ -z "$bucket" ] && continue

        OBJECT_COUNT=$(aws s3 ls "s3://${bucket}" --recursive 2>/dev/null | wc -l || echo "0")

        S3_BUCKETS[$INDEX]="$bucket"

        echo "  [$INDEX] $bucket"
        echo "      Objects: $OBJECT_COUNT"
        ((INDEX++))
    done <<< "$ALL_BUCKETS"
fi

TOTAL_S3_BUCKETS=$((INDEX - 1))

if [ $TOTAL_S3_BUCKETS -eq 0 ]; then
    print_info "No S3 buckets found"
else
    print_success "Found $TOTAL_S3_BUCKETS S3 bucket(s)"
fi

# 5. Check Secrets Manager
print_info "Scanning for Secrets Manager secrets..."

SECRETS=$(aws secretsmanager list-secrets --region "$REGION" \
    --query 'SecretList[?contains(Name, `elastic-serverless-forwarder`) || contains(Name, `elastic-waf`)].[Name,ARN]' \
    --output text 2>/dev/null || echo "")

declare -a SECRET_NAMES
declare -a SECRET_ARNS

INDEX=1
if [ -n "$SECRETS" ]; then
    while IFS=$'\t' read -r name arn; do
        SECRET_NAMES[$INDEX]="$name"
        SECRET_ARNS[$INDEX]="$arn"

        echo "  [$INDEX] $name"
        echo "      ARN: $arn"
        ((INDEX++))
    done <<< "$SECRETS"
fi

TOTAL_SECRETS=$((INDEX - 1))

if [ $TOTAL_SECRETS -eq 0 ]; then
    print_info "No Secrets Manager secrets found"
else
    print_success "Found $TOTAL_SECRETS secret(s)"
fi

# 6. Check WAF Web ACLs (created by Firewall Manager)
print_info "Scanning for WAF Web ACLs..."

WAF_ACLS=$(aws wafv2 list-web-acls --scope REGIONAL --region "$REGION" \
    --query 'WebACLs[*].[Name,Id,ARN,Description]' \
    --output text 2>/dev/null || echo "")

declare -a WAF_ACL_NAMES
declare -a WAF_ACL_IDS
declare -a WAF_ACL_ARNS

INDEX=1
if [ -n "$WAF_ACLS" ]; then
    while IFS=$'\t' read -r name id arn description; do
        WAF_ACL_NAMES[$INDEX]="$name"
        WAF_ACL_IDS[$INDEX]="$id"
        WAF_ACL_ARNS[$INDEX]="$arn"

        # Check if managed by Firewall Manager
        if echo "$description" | grep -q "Firewall Manager\|FMS"; then
            echo "  [$INDEX] $name (Managed by Firewall Manager)"
        else
            echo "  [$INDEX] $name"
        fi
        echo "      Description: $description"
        ((INDEX++))
    done <<< "$WAF_ACLS"
fi

TOTAL_WAF_ACLS=$((INDEX - 1))

if [ $TOTAL_WAF_ACLS -eq 0 ]; then
    print_info "No WAF Web ACLs found"
else
    print_success "Found $TOTAL_WAF_ACLS WAF Web ACL(s)"
fi

# 7. Check Firewall Manager Administrator
print_info "Checking Firewall Manager administrator status..."

FMS_ADMIN=$(aws fms get-admin-account --query 'AdminAccount' --output text 2>/dev/null || echo "")

if [ -n "$FMS_ADMIN" ] && [ "$FMS_ADMIN" != "None" ]; then
    print_success "Firewall Manager administrator: $FMS_ADMIN"

    if [ "$FMS_ADMIN" = "$ACCOUNT_ID" ]; then
        echo "      (This is the current account)"
        FMS_ADMIN_IS_CURRENT=true
    else
        echo "      (Different from current account: $ACCOUNT_ID)"
        FMS_ADMIN_IS_CURRENT=false
    fi
else
    print_info "No Firewall Manager administrator set"
    FMS_ADMIN_IS_CURRENT=false
fi

# Summary and confirmation
print_section "Deletion Summary"

RESOURCES_TO_DELETE=false

print_warning "The following resources will be PERMANENTLY DELETED:"
echo ""

if [ $TOTAL_FMS_POLICIES -gt 0 ]; then
    echo "  ✗ Firewall Manager Policies: $TOTAL_FMS_POLICIES"
    for i in $(seq 1 $TOTAL_FMS_POLICIES); do
        echo "      - ${FMS_POLICY_NAMES[$i]}"
    done
    RESOURCES_TO_DELETE=true
fi

if [ $TOTAL_CFN_STACKS -gt 0 ]; then
    echo "  ✗ CloudFormation Stacks: $TOTAL_CFN_STACKS"
    for i in $(seq 1 $TOTAL_CFN_STACKS); do
        echo "      - ${CFN_STACK_NAMES[$i]} (includes Lambda, IAM, event mappings)"
    done
    RESOURCES_TO_DELETE=true
fi

if [ $TOTAL_SQS_QUEUES -gt 0 ]; then
    echo "  ✗ SQS Queues: $TOTAL_SQS_QUEUES"
    for i in $(seq 1 $TOTAL_SQS_QUEUES); do
        echo "      - $(basename ${SQS_QUEUE_URLS[$i]})"
    done
    RESOURCES_TO_DELETE=true
fi

if [ $TOTAL_S3_BUCKETS -gt 0 ]; then
    echo "  ✗ S3 Buckets (with ALL contents): $TOTAL_S3_BUCKETS"
    for i in $(seq 1 $TOTAL_S3_BUCKETS); do
        echo "      - ${S3_BUCKETS[$i]}"
    done
    RESOURCES_TO_DELETE=true
fi

if [ $TOTAL_SECRETS -gt 0 ]; then
    echo "  ✗ Secrets Manager Secrets: $TOTAL_SECRETS"
    for i in $(seq 1 $TOTAL_SECRETS); do
        echo "      - ${SECRET_NAMES[$i]}"
    done
    RESOURCES_TO_DELETE=true
fi

if [ $TOTAL_WAF_ACLS -gt 0 ]; then
    echo "  ℹ WAF Web ACLs found: $TOTAL_WAF_ACLS"
    echo "      (Will be automatically deleted when Firewall Manager policy is removed)"
fi

echo ""

if [ "$FMS_ADMIN_IS_CURRENT" = true ]; then
    read -p "Disassociate Firewall Manager administrator? (y/N): " DISASSOCIATE_FMS_ADMIN
else
    DISASSOCIATE_FMS_ADMIN="N"
fi

if [[ "$DISASSOCIATE_FMS_ADMIN" =~ ^[Yy]$ ]]; then
    echo "  ✗ Firewall Manager Administrator (will be disassociated)"
fi

if [ "$RESOURCES_TO_DELETE" = false ]; then
    echo ""
    print_info "No resources found to delete!"
    exit 0
fi

echo ""
print_error "THIS CANNOT BE UNDONE!"
print_warning "This will affect ALL accounts in your AWS Organization!"
echo ""

read -p "Type 'DELETE' to confirm: " CONFIRM

if [ "$CONFIRM" != "DELETE" ]; then
    echo "Aborted."
    exit 0
fi

# Execute deletions
print_section "Starting Cleanup"

# 1. Delete Firewall Manager Policies
if [ $TOTAL_FMS_POLICIES -gt 0 ]; then
    echo "[1/7] Deleting Firewall Manager Policies..."
    echo ""

    for i in $(seq 1 $TOTAL_FMS_POLICIES); do
        POLICY_NAME="${FMS_POLICY_NAMES[$i]}"
        POLICY_ID="${FMS_POLICY_IDS[$i]}"

        print_info "Deleting policy: $POLICY_NAME"

        if aws fms delete-policy --policy-id "$POLICY_ID" --region "$REGION" --delete-all-policy-resources 2>/dev/null; then
            print_success "Deleted Firewall Manager policy: $POLICY_NAME"
            echo "  (WAF Web ACLs created by this policy will be automatically removed)"
        else
            print_error "Failed to delete policy: $POLICY_NAME"
        fi
    done

    echo ""
    print_info "Waiting 30 seconds for Firewall Manager cleanup to propagate..."
    sleep 30
else
    echo "[1/7] No Firewall Manager policies to delete"
fi

# 2. Delete CloudFormation Stacks
if [ $TOTAL_CFN_STACKS -gt 0 ]; then
    echo ""
    echo "[2/7] Deleting CloudFormation Stacks..."
    echo ""

    for i in $(seq 1 $TOTAL_CFN_STACKS); do
        STACK_NAME="${CFN_STACK_NAMES[$i]}"

        print_info "Deleting stack: $STACK_NAME"

        if aws cloudformation delete-stack --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null; then
            print_success "Initiated deletion of stack: $STACK_NAME"

            echo "  Waiting for stack deletion to complete..."
            aws cloudformation wait stack-delete-complete --stack-name "$STACK_NAME" --region "$REGION" 2>/dev/null || true

            print_success "Deleted CloudFormation stack: $STACK_NAME"
        else
            print_error "Failed to delete stack: $STACK_NAME"
        fi
    done
else
    echo ""
    echo "[2/7] No CloudFormation stacks to delete"
fi

# 3. Delete SQS Queues
if [ $TOTAL_SQS_QUEUES -gt 0 ]; then
    echo ""
    echo "[3/7] Deleting SQS Queues..."
    echo ""

    for i in $(seq 1 $TOTAL_SQS_QUEUES); do
        QUEUE_URL="${SQS_QUEUE_URLS[$i]}"
        QUEUE_NAME=$(basename "$QUEUE_URL")

        print_info "Deleting queue: $QUEUE_NAME"

        if aws sqs delete-queue --queue-url "$QUEUE_URL" --region "$REGION" 2>/dev/null; then
            print_success "Deleted SQS queue: $QUEUE_NAME"
        else
            print_error "Failed to delete queue: $QUEUE_NAME"
        fi
    done
else
    echo ""
    echo "[3/7] No SQS queues to delete"
fi

# 4. Delete S3 Buckets
if [ $TOTAL_S3_BUCKETS -gt 0 ]; then
    echo ""
    echo "[4/7] Deleting S3 Buckets..."
    echo ""

    for i in $(seq 1 $TOTAL_S3_BUCKETS); do
        BUCKET="${S3_BUCKETS[$i]}"

        print_info "Removing S3 event notifications from: $BUCKET"
        aws s3api put-bucket-notification-configuration \
            --bucket "$BUCKET" \
            --notification-configuration '{}' 2>/dev/null || true

        print_info "Deleting bucket (with all contents): $BUCKET"

        if aws s3 rb "s3://${BUCKET}" --force 2>/dev/null; then
            print_success "Deleted S3 bucket: $BUCKET"
        else
            print_error "Failed to delete bucket: $BUCKET"
            print_info "Try manually: aws s3 rb s3://${BUCKET} --force"
        fi
    done
else
    echo ""
    echo "[4/7] No S3 buckets to delete"
fi

# 5. Delete Secrets Manager Secrets
if [ $TOTAL_SECRETS -gt 0 ]; then
    echo ""
    echo "[5/7] Deleting Secrets Manager Secrets..."
    echo ""

    for i in $(seq 1 $TOTAL_SECRETS); do
        SECRET_NAME="${SECRET_NAMES[$i]}"

        print_info "Deleting secret: $SECRET_NAME"

        # Force delete without recovery window
        if aws secretsmanager delete-secret \
            --secret-id "$SECRET_NAME" \
            --force-delete-without-recovery \
            --region "$REGION" 2>/dev/null; then
            print_success "Deleted secret: $SECRET_NAME"
        else
            print_error "Failed to delete secret: $SECRET_NAME"
        fi
    done
else
    echo ""
    echo "[5/7] No Secrets Manager secrets to delete"
fi

# 6. Check for remaining WAF Web ACLs
echo ""
echo "[6/7] Checking for remaining WAF Web ACLs..."
echo ""

REMAINING_ACLS=$(aws wafv2 list-web-acls --scope REGIONAL --region "$REGION" \
    --query 'WebACLs[*].Name' --output text 2>/dev/null || echo "")

if [ -n "$REMAINING_ACLS" ]; then
    print_warning "Some WAF Web ACLs still exist:"
    echo "$REMAINING_ACLS"
    print_info "These may be managed by Firewall Manager and will be removed after policy deletion propagates"
    print_info "Or they may be manually created and need manual deletion"
else
    print_success "No WAF Web ACLs remaining"
fi

# 7. Optionally disassociate Firewall Manager Administrator
if [[ "$DISASSOCIATE_FMS_ADMIN" =~ ^[Yy]$ ]]; then
    echo ""
    echo "[7/7] Disassociating Firewall Manager Administrator..."
    echo ""

    print_warning "This will remove Firewall Manager admin for the ENTIRE organization"
    read -p "Are you absolutely sure? Type 'YES' to confirm: " FINAL_CONFIRM

    if [ "$FINAL_CONFIRM" = "YES" ]; then
        if aws fms disassociate-admin-account 2>/dev/null; then
            print_success "Disassociated Firewall Manager administrator"
        else
            print_error "Failed to disassociate Firewall Manager administrator"
        fi
    else
        print_info "Skipped Firewall Manager administrator disassociation"
    fi
else
    echo ""
    echo "[7/7] Firewall Manager administrator not disassociated"
fi

# Final summary
print_section "Cleanup Complete!"

echo "Summary of deleted resources:"
echo ""
echo "  ✓ Firewall Manager Policies: $TOTAL_FMS_POLICIES"
echo "  ✓ CloudFormation Stacks: $TOTAL_CFN_STACKS"
echo "  ✓ SQS Queues: $TOTAL_SQS_QUEUES"
echo "  ✓ S3 Buckets: $TOTAL_S3_BUCKETS"
echo "  ✓ Secrets Manager Secrets: $TOTAL_SECRETS"

if [[ "$DISASSOCIATE_FMS_ADMIN" =~ ^[Yy]$ ]] && [ "$FINAL_CONFIRM" = "YES" ]; then
    echo "  ✓ Firewall Manager Administrator: Disassociated"
fi

echo ""
print_success "Cleanup completed successfully!"
echo ""
print_info "Note: Some resources (like WAF Web ACLs managed by Firewall Manager)"
print_info "may take a few minutes to be fully removed from all accounts."
echo ""
