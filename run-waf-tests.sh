#!/bin/bash
# Quick start script for WAF load testing against GAIG PDF ALB
# Also includes CloudTrail event generation for audit log testing

TARGET_URL="https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/"
REGION="us-east-1"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_info() { echo -e "${BLUE}ℹ${NC} $1"; }
print_warning() { echo -e "${YELLOW}⚠${NC} $1"; }

echo "=========================================="
echo "AWS WAF Testing Suite"
echo "=========================================="
echo ""
echo "Target ALB: $TARGET_URL"
echo ""

echo "Available test types:"
echo ""
echo "WAF Load Tests (generates WAF logs):"
echo "  1. Quick Test (100 requests, 10 concurrent)"
echo "  2. Medium Test (500 requests, 20 concurrent)"
echo "  3. Heavy Test (1000 requests, 50 concurrent)"
echo "  4. Sequential Test (100 requests, no concurrency)"
echo "  5. Custom Test"
echo ""
echo "CloudTrail Audit Tests (generates CloudTrail events):"
echo "  6. WAF Config Change Test (Create/Delete Web ACL & Rule Group)"
echo "  7. WAF Failed Delete Test (Generates failed CloudTrail events)"
echo ""
echo "Combined Tests:"
echo "  8. Full Test Suite (WAF Load + CloudTrail Events)"
echo ""
read -p "Select test [1-8]: " choice

# Function to run WAF load test
run_waf_load_test() {
    local test_type="$1"

    # Check if Python is available
    if ! command -v python3 &> /dev/null; then
        echo "Error: Python 3 is required but not installed"
        return 1
    fi

    # Activate virtual environment if it exists
    if [ -d "venv" ]; then
        print_info "Activating virtual environment..."
        source venv/bin/activate
    elif ! python3 -c "import requests" 2>/dev/null; then
        echo "Error: Python dependencies not installed"
        echo "Please run: ./setup-venv.sh"
        return 1
    fi

    case $test_type in
        quick)
            echo "Running Quick Test..."
            python3 waf-load-tester.py "$TARGET_URL" -n 100 -c 10 -o quick-test-results.json
            ;;
        medium)
            echo "Running Medium Test..."
            python3 waf-load-tester.py "$TARGET_URL" -n 500 -c 20 -o medium-test-results.json
            ;;
        heavy)
            echo "Running Heavy Test..."
            python3 waf-load-tester.py "$TARGET_URL" -n 1000 -c 50 -o heavy-test-results.json
            ;;
        sequential)
            echo "Running Sequential Test..."
            python3 waf-load-tester.py "$TARGET_URL" -n 100 -s -o sequential-test-results.json
            ;;
    esac
}

# Function to run CloudTrail WAF events test
run_cloudtrail_test() {
    local TIMESTAMP=$(date +%s)
    local TEST_WEB_ACL_NAME="test-cloudtrail-webacl-${TIMESTAMP}"
    local TEST_RULE_GROUP_NAME="test-cloudtrail-rulegroup-${TIMESTAMP}"

    echo ""
    echo "=========================================="
    echo "CloudTrail WAF Events Test"
    echo "=========================================="
    echo ""
    echo "This test will create and delete temporary WAF resources"
    echo "to generate CloudTrail events for Elasticsearch."
    echo ""

    # ==========================================
    # Part 1: Web ACL Create/Delete
    # ==========================================
    print_info "Creating temporary Web ACL: $TEST_WEB_ACL_NAME"

    WEB_ACL_RESPONSE=$(aws wafv2 create-web-acl \
        --name "$TEST_WEB_ACL_NAME" \
        --scope REGIONAL \
        --default-action Allow={} \
        --description "Temporary test Web ACL for CloudTrail verification" \
        --visibility-config SampledRequestsEnabled=false,CloudWatchMetricsEnabled=false,MetricName="$TEST_WEB_ACL_NAME" \
        --rules '[{
            "Name": "TestBlockRule",
            "Priority": 0,
            "Statement": {
                "ByteMatchStatement": {
                    "SearchString": "cloudtrail-test-string",
                    "FieldToMatch": {"UriPath": {}},
                    "TextTransformations": [{"Priority": 0, "Type": "NONE"}],
                    "PositionalConstraint": "CONTAINS"
                }
            },
            "Action": {"Block": {}},
            "VisibilityConfig": {
                "SampledRequestsEnabled": false,
                "CloudWatchMetricsEnabled": false,
                "MetricName": "TestBlockRule"
            }
        }]' \
        --region "$REGION" 2>&1)

    if [ $? -eq 0 ]; then
        WEB_ACL_ID=$(echo "$WEB_ACL_RESPONSE" | jq -r '.Summary.Id')
        WEB_ACL_ARN=$(echo "$WEB_ACL_RESPONSE" | jq -r '.Summary.ARN')
        print_success "Created Web ACL: $TEST_WEB_ACL_NAME (ID: $WEB_ACL_ID)"
    else
        echo "Error creating Web ACL:"
        echo "$WEB_ACL_RESPONSE"
        return 1
    fi

    print_info "Waiting 5 seconds..."
    sleep 5

    # Delete the Web ACL
    print_info "Deleting temporary Web ACL..."

    LOCK_TOKEN=$(aws wafv2 get-web-acl \
        --name "$TEST_WEB_ACL_NAME" \
        --scope REGIONAL \
        --id "$WEB_ACL_ID" \
        --region "$REGION" \
        --query 'LockToken' \
        --output text)

    aws wafv2 delete-web-acl \
        --name "$TEST_WEB_ACL_NAME" \
        --scope REGIONAL \
        --id "$WEB_ACL_ID" \
        --lock-token "$LOCK_TOKEN" \
        --region "$REGION"

    print_success "Deleted Web ACL: $TEST_WEB_ACL_NAME"

    # ==========================================
    # Part 2: Rule Group Create/Delete
    # ==========================================
    echo ""
    print_info "Creating temporary Rule Group: $TEST_RULE_GROUP_NAME"

    RULE_GROUP_RESPONSE=$(aws wafv2 create-rule-group \
        --name "$TEST_RULE_GROUP_NAME" \
        --scope REGIONAL \
        --capacity 10 \
        --description "Temporary test rule group for CloudTrail verification" \
        --visibility-config SampledRequestsEnabled=false,CloudWatchMetricsEnabled=false,MetricName="$TEST_RULE_GROUP_NAME" \
        --rules '[{
            "Name": "TestBlockRule",
            "Priority": 0,
            "Statement": {
                "ByteMatchStatement": {
                    "SearchString": "cloudtrail-test-string",
                    "FieldToMatch": {"UriPath": {}},
                    "TextTransformations": [{"Priority": 0, "Type": "NONE"}],
                    "PositionalConstraint": "CONTAINS"
                }
            },
            "Action": {"Block": {}},
            "VisibilityConfig": {
                "SampledRequestsEnabled": false,
                "CloudWatchMetricsEnabled": false,
                "MetricName": "TestBlockRule"
            }
        }]' \
        --region "$REGION" 2>&1)

    if [ $? -eq 0 ]; then
        RULE_GROUP_ID=$(echo "$RULE_GROUP_RESPONSE" | jq -r '.Summary.Id')
        print_success "Created Rule Group: $TEST_RULE_GROUP_NAME (ID: $RULE_GROUP_ID)"
    else
        echo "Error creating Rule Group:"
        echo "$RULE_GROUP_RESPONSE"
        return 1
    fi

    print_info "Waiting 5 seconds..."
    sleep 5

    # Delete the Rule Group
    print_info "Deleting temporary Rule Group..."

    LOCK_TOKEN=$(aws wafv2 get-rule-group \
        --name "$TEST_RULE_GROUP_NAME" \
        --scope REGIONAL \
        --id "$RULE_GROUP_ID" \
        --region "$REGION" \
        --query 'LockToken' \
        --output text)

    aws wafv2 delete-rule-group \
        --name "$TEST_RULE_GROUP_NAME" \
        --scope REGIONAL \
        --id "$RULE_GROUP_ID" \
        --lock-token "$LOCK_TOKEN" \
        --region "$REGION"

    print_success "Deleted Rule Group: $TEST_RULE_GROUP_NAME"

    echo ""
    echo "CloudTrail events generated:"
    echo "  • CreateWebACL"
    echo "  • DeleteWebACL"
    echo "  • CreateRuleGroup"
    echo "  • DeleteRuleGroup"
    echo ""
    echo "Events will appear in Elasticsearch (logs-aws.cloudtrail-default) within ~15 minutes"
    echo ""
    echo "Kibana search query:"
    echo '  eventSource: "wafv2.amazonaws.com" AND eventName: (CreateWebACL OR DeleteWebACL OR CreateRuleGroup OR DeleteRuleGroup)'
    echo ""
}

# Function to run CloudTrail failed delete test
run_failed_delete_test() {
    # FMS-managed Web ACL details
    local FMS_WEB_ACL_NAME="FMManagedWebACLV2-FMS-WAF-Policy-1763666994772"
    local FMS_WEB_ACL_ID="0bba8af0-f0a1-4bc6-b32c-283d82b996ce"

    # Fake Rule Group details (non-existent)
    local FAKE_RULE_GROUP_NAME="non-existent-rule-group"
    local FAKE_RULE_GROUP_ID="00000000-0000-0000-0000-000000000000"

    echo ""
    echo "=========================================="
    echo "CloudTrail Failed Delete Test"
    echo "=========================================="
    echo ""
    echo "This test will attempt to delete protected/non-existent WAF resources"
    echo "to generate FAILED CloudTrail events for Elasticsearch."
    echo ""
    echo "These events will have errorCode fields set, useful for security alerting."
    echo ""

    # ==========================================
    # Part 1: Attempt to delete FMS-managed Web ACL
    # ==========================================
    print_info "Attempting to delete FMS-managed Web ACL (will fail)..."
    print_info "Web ACL: $FMS_WEB_ACL_NAME"

    # Get the lock token first
    LOCK_TOKEN=$(aws wafv2 get-web-acl \
        --name "$FMS_WEB_ACL_NAME" \
        --scope REGIONAL \
        --id "$FMS_WEB_ACL_ID" \
        --region "$REGION" \
        --query 'LockToken' \
        --output text 2>/dev/null)

    if [ -n "$LOCK_TOKEN" ] && [ "$LOCK_TOKEN" != "None" ]; then
        # Attempt delete (will fail because FMS-managed)
        DELETE_RESULT=$(aws wafv2 delete-web-acl \
            --name "$FMS_WEB_ACL_NAME" \
            --scope REGIONAL \
            --id "$FMS_WEB_ACL_ID" \
            --lock-token "$LOCK_TOKEN" \
            --region "$REGION" 2>&1)

        if [ $? -ne 0 ]; then
            print_success "Delete failed as expected (WAFOptimisticLockException)"
            print_info "Error: Cannot delete FMS-managed Web ACL"
        else
            print_warning "Unexpected: Delete succeeded (this shouldn't happen)"
        fi
    else
        print_warning "Could not get lock token for FMS Web ACL"
    fi

    echo ""

    # ==========================================
    # Part 2: Attempt to delete non-existent Rule Group
    # ==========================================
    print_info "Attempting to delete non-existent Rule Group (will fail)..."
    print_info "Rule Group: $FAKE_RULE_GROUP_NAME"

    DELETE_RESULT=$(aws wafv2 delete-rule-group \
        --name "$FAKE_RULE_GROUP_NAME" \
        --scope REGIONAL \
        --id "$FAKE_RULE_GROUP_ID" \
        --lock-token "fake-lock-token" \
        --region "$REGION" 2>&1)

    if [ $? -ne 0 ]; then
        print_success "Delete failed as expected (WAFNonexistentItemException)"
        print_info "Error: Rule group does not exist"
    else
        print_warning "Unexpected: Delete succeeded (this shouldn't happen)"
    fi

    echo ""

    # ==========================================
    # Part 3: Attempt to delete non-existent Web ACL
    # ==========================================
    print_info "Attempting to delete non-existent Web ACL (will fail)..."

    DELETE_RESULT=$(aws wafv2 delete-web-acl \
        --name "non-existent-web-acl" \
        --scope REGIONAL \
        --id "00000000-0000-0000-0000-000000000001" \
        --lock-token "fake-lock-token" \
        --region "$REGION" 2>&1)

    if [ $? -ne 0 ]; then
        print_success "Delete failed as expected (WAFNonexistentItemException)"
        print_info "Error: Web ACL does not exist"
    else
        print_warning "Unexpected: Delete succeeded (this shouldn't happen)"
    fi

    echo ""
    echo "CloudTrail events generated (with errors):"
    echo "  • DeleteWebACL (errorCode: WAFOptimisticLockException or WAFAssociatedItemException)"
    echo "  • DeleteRuleGroup (errorCode: WAFNonexistentItemException)"
    echo "  • DeleteWebACL (errorCode: WAFNonexistentItemException)"
    echo ""
    echo "Events will appear in Elasticsearch (logs-aws.cloudtrail-default) within ~15 minutes"
    echo ""
    echo "Kibana search query for failed events:"
    echo '  eventSource: "wafv2.amazonaws.com" AND errorCode: *'
    echo ""
}

case $choice in
    1)
        run_waf_load_test "quick"
        ;;
    2)
        run_waf_load_test "medium"
        ;;
    3)
        run_waf_load_test "heavy"
        ;;
    4)
        run_waf_load_test "sequential"
        ;;
    5)
        # Check Python first
        if ! command -v python3 &> /dev/null; then
            echo "Error: Python 3 is required but not installed"
            exit 1
        fi
        if [ -d "venv" ]; then
            source venv/bin/activate
        fi

        read -p "Number of requests: " num_requests
        read -p "Concurrency level: " concurrency
        read -p "Output file (optional): " output_file

        if [ -n "$output_file" ]; then
            python3 waf-load-tester.py "$TARGET_URL" -n "$num_requests" -c "$concurrency" -o "$output_file"
        else
            python3 waf-load-tester.py "$TARGET_URL" -n "$num_requests" -c "$concurrency"
        fi
        ;;
    6)
        run_cloudtrail_test
        ;;
    7)
        run_failed_delete_test
        ;;
    8)
        echo ""
        echo "=========================================="
        echo "Running Full Test Suite"
        echo "=========================================="
        echo ""

        echo "Step 1/3: WAF Load Test (Quick)"
        echo "------------------------------"
        run_waf_load_test "quick"

        echo ""
        echo "Step 2/3: CloudTrail Events Test"
        echo "--------------------------------"
        run_cloudtrail_test

        echo ""
        echo "Step 3/3: Failed Delete Test"
        echo "----------------------------"
        run_failed_delete_test

        echo ""
        echo "=========================================="
        echo "Full Test Suite Complete!"
        echo "=========================================="
        echo ""
        echo "Results will be available in Elasticsearch:"
        echo "  • WAF Logs: logs-aws.waf-default (within ~5 minutes)"
        echo "  • CloudTrail: logs-aws.cloudtrail-default (within ~15 minutes)"
        echo ""
        ;;
    *)
        echo "Invalid choice. Running default Quick Test..."
        run_waf_load_test "quick"
        ;;
esac

echo ""
echo "Test completed!"
