#!/bin/bash
# Quick start script for WAF load testing against GAIG PDF ALB

TARGET_URL="https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/"

echo "=========================================="
echo "AWS WAF Load Testing - Quick Start"
echo "=========================================="
echo ""
echo "Target: $TARGET_URL"
echo ""

# Check if Python is available
if ! command -v python3 &> /dev/null; then
    echo "Error: Python 3 is required but not installed"
    exit 1
fi

# Activate virtual environment if it exists
if [ -d "venv" ]; then
    echo "Activating virtual environment..."
    source venv/bin/activate
    echo ""
elif ! python3 -c "import requests" 2>/dev/null; then
    echo "Error: Python dependencies not installed"
    echo "Please run: ./setup-venv.sh"
    echo ""
    exit 1
fi

# Default test configurations
echo "Available test configurations:"
echo ""
echo "1. Quick Test (100 requests, 10 concurrent)"
echo "2. Medium Test (500 requests, 20 concurrent)"
echo "3. Heavy Test (1000 requests, 50 concurrent)"
echo "4. Sequential Test (100 requests, no concurrency)"
echo "5. Custom Test"
echo ""
read -p "Select test configuration [1-5]: " choice

case $choice in
    1)
        echo "Running Quick Test..."
        python3 waf-load-tester.py "$TARGET_URL" -n 100 -c 10 -o quick-test-results.json
        ;;
    2)
        echo "Running Medium Test..."
        python3 waf-load-tester.py "$TARGET_URL" -n 500 -c 20 -o medium-test-results.json
        ;;
    3)
        echo "Running Heavy Test..."
        python3 waf-load-tester.py "$TARGET_URL" -n 1000 -c 50 -o heavy-test-results.json
        ;;
    4)
        echo "Running Sequential Test..."
        python3 waf-load-tester.py "$TARGET_URL" -n 100 -s -o sequential-test-results.json
        ;;
    5)
        read -p "Number of requests: " num_requests
        read -p "Concurrency level: " concurrency
        read -p "Output file (optional): " output_file

        if [ -n "$output_file" ]; then
            python3 waf-load-tester.py "$TARGET_URL" -n "$num_requests" -c "$concurrency" -o "$output_file"
        else
            python3 waf-load-tester.py "$TARGET_URL" -n "$num_requests" -c "$concurrency"
        fi
        ;;
    *)
        echo "Invalid choice. Running default Quick Test..."
        python3 waf-load-tester.py "$TARGET_URL" -n 100 -c 10
        ;;
esac

echo ""
echo "Test completed!"
