# WAF Load Testing - Quick Start Guide

## Step 1: Setup (One-time)

```bash
./setup-venv.sh
```

This creates a Python virtual environment and installs all dependencies.

## Step 2: Run Tests

### Option A: Interactive Mode (Recommended)
```bash
./run-waf-tests.sh
```

Select from pre-configured test profiles:
1. Quick Test (100 requests, 10 concurrent)
2. Medium Test (500 requests, 20 concurrent)
3. Heavy Test (1000 requests, 50 concurrent)
4. Sequential Test (100 requests, no concurrency)
5. Custom Test

### Option B: Direct Command Line

First, activate the virtual environment:
```bash
source venv/bin/activate
```

Then run the load tester:
```bash
# Basic test
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 100 -c 10

# Heavy load test
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 1000 -c 50

# Save results to JSON
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 500 -c 20 -o results.json
```

## Common Commands

```bash
# Show help and all options
source venv/bin/activate
./waf-load-tester.py --help

# Quick test with results export
source venv/bin/activate
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 100 -c 10 -o quick-test.json

# Sequential test (no concurrency, good for debugging)
source venv/bin/activate
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 50 -s

# Heavy load test
source venv/bin/activate
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 1000 -c 50 -o heavy-load.json
```

## Command Line Options

- `-n, --num-requests` - Number of requests to send (default: 100)
- `-c, --concurrency` - Number of concurrent workers (default: 10)
- `-s, --sequential` - Run tests sequentially instead of concurrently
- `-o, --output` - Save results to JSON file
- `-t, --timeout` - Request timeout in seconds (default: 10)

## What Gets Tested

The load tester randomly distributes tests across 8 attack categories:

1. **SQL Injection** (SQLi) - 4 test vectors
2. **Cross-Site Scripting** (XSS) - 4 test vectors
3. **Local File Inclusion** (LFI) - 3 test vectors
4. **Remote Code Execution** (RCE) - 3 test vectors
5. **HTTP Protocol Attacks** - 2 test vectors
6. **Scanner Detection** - 4 test vectors
7. **Known Exploits** - 3 test vectors
8. **Session Fixation** - 1 test vector

Each test simulates a real attack that should trigger AWS Managed WAF rules.

## Expected Results

With AWS WAF properly configured, you should see:
- **80-100% block rate** for malicious requests
- **403 Forbidden** status codes for blocked requests
- Attack logs in your S3 bucket: `aws-waf-logs-{account-id}`
- Logs forwarded to Elasticsearch (if configured)

## Example Output

```
================================================================================
WAF LOAD TEST REPORT
================================================================================

Test Configuration:
  Target URL: https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/
  Total Requests: 100
  Concurrency: 10
  Duration: 12.34 seconds
  Requests/sec: 8.10

Overall Results:
  Total Requests: 100
  Blocked (403): 87 (87.0%)
  Allowed: 13 (13.0%)
  Errors: 0

Results by Attack Category:
  Category        Sent     Blocked    Allowed    Block Rate
  ------------------------------------------------------------
  SQLi            21       18         3          85.7%
  XSS             18       14         4          77.8%
  RCE             15       14         1          93.3%
  ...
```

## Troubleshooting

### Module not found error
```bash
# Run setup again
./setup-venv.sh
```

### Permission denied
```bash
chmod +x setup-venv.sh run-waf-tests.sh waf-load-tester.py
```

### Connection timeout
Increase timeout:
```bash
./waf-load-tester.py <url> -t 30  # 30 second timeout
```

### Too many concurrent connections
Reduce concurrency:
```bash
./waf-load-tester.py <url> -c 5  # Only 5 concurrent requests
```

## Verify WAF Logs

After running tests, check:

1. **AWS WAF Console**
   - Navigate to: WAF & Shield → Web ACLs → Logging
   - Look for 403 responses and rule triggers

2. **S3 Bucket**
   ```bash
   aws s3 ls s3://aws-waf-logs-{account-id}/ --recursive | tail -20
   ```

3. **Elasticsearch** (if configured)
   - Index: `logs-aws.waf-default`
   - Filter by time range of your test

## Best Practices

1. ✅ Start with Quick Test (100 requests)
2. ✅ Review WAF logs after each test
3. ✅ Save results with `-o` flag for comparison
4. ✅ Gradually increase load (100 → 500 → 1000)
5. ✅ Monitor your ALB and backend during tests
6. ⚠️ Only test systems you own or have permission to test

## Need More Help?

See full documentation: `WAF-LOAD-TESTING.md`
