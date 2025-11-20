# AWS WAF Load Testing Harness

Comprehensive load testing tool for AWS WAF that exercises both the **AWS Managed Rules Core Rule Set** and **Known Bad Inputs** rules with random distribution.

## Features

- **8 Attack Categories** with 25+ test vectors
- **Random Distribution** across all rule types
- **Concurrent Execution** for realistic load testing
- **Detailed Reporting** with category-level statistics
- **JSON Export** for further analysis

## Attack Categories Tested

### AWS Core Rule Set

#### 1. SQL Injection (SQLi)
- Query parameter injection
- POST body injection
- UNION-based attacks
- Cookie-based injection

#### 2. Cross-Site Scripting (XSS)
- Reflected XSS in parameters
- DOM-based XSS
- Cookie-based XSS
- Event handler injection

#### 3. Local File Inclusion (LFI)
- Path traversal attacks (Unix)
- Path traversal attacks (Windows)
- Directory traversal in URIs

#### 4. Remote Code Execution (RCE)
- Unix shell command injection
- PHP code injection
- Python eval injection

#### 5. HTTP Protocol Violations
- Invalid Content-Length headers
- HTTP header injection
- Request smuggling attempts

#### 6. Session Fixation
- Session ID manipulation

### AWS Known Bad Inputs

#### 7. Scanner Detection
- Nikto vulnerability scanner
- Nmap scanner
- SQLMap scanner
- Burp Suite scanner

#### 8. Known Exploit Attempts
- Shellshock (CVE-2014-6271)
- Log4Shell (CVE-2021-44228)
- Apache Struts exploits

## Quick Start

### Option 1: Interactive Script
```bash
./run-waf-tests.sh
```

Select from pre-configured test profiles:
1. **Quick Test** - 100 requests, 10 concurrent
2. **Medium Test** - 500 requests, 20 concurrent
3. **Heavy Test** - 1000 requests, 50 concurrent
4. **Sequential Test** - 100 requests, no concurrency
5. **Custom Test** - Define your own parameters

### Option 2: Direct Command Line

```bash
# Quick test with 100 requests
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 100 -c 10

# Heavy load test with 1000 requests and 50 workers
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 1000 -c 50

# Sequential test (no concurrency) with results export
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 100 -s -o results.json
```

## Command Line Options

```
usage: waf-load-tester.py [-h] [-n NUM_REQUESTS] [-c CONCURRENCY] [-s] [-o OUTPUT] [-t TIMEOUT] url

positional arguments:
  url                   Target URL (e.g., https://example.com)

optional arguments:
  -h, --help            show this help message and exit
  -n NUM_REQUESTS, --num-requests NUM_REQUESTS
                        Number of requests to send (default: 100)
  -c CONCURRENCY, --concurrency CONCURRENCY
                        Number of concurrent workers (default: 10)
  -s, --sequential      Run tests sequentially instead of concurrently
  -o OUTPUT, --output OUTPUT
                        Save results to JSON file
  -t TIMEOUT, --timeout TIMEOUT
                        Request timeout in seconds (default: 10)
```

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

Response Code Distribution:
  200: 13 (13.0%)
  403: 87 (87.0%)

Results by Attack Category:
  Category        Sent     Blocked    Allowed    Block Rate
  ------------------------------------------------------------
  EXPLOIT         14       12         2          85.7%
  LFI             10       9          1          90.0%
  PROTOCOL        8        7          1          87.5%
  RCE             15       14         1          93.3%
  SCANNER         11       10         1          90.9%
  SESSION         3        3          0          100.0%
  SQLi            21       18         3          85.7%
  XSS             18       14         4          77.8%

================================================================================
```

## Understanding Results

### HTTP Status Codes
- **403 Forbidden** - Request blocked by WAF (expected for malicious traffic)
- **200 OK** - Request allowed through (potential WAF bypass)
- **500 Internal Server Error** - Backend error (may indicate successful attack)
- **0 (Error)** - Connection timeout or network error

### Block Rate Analysis
- **90-100%** - Excellent protection
- **70-89%** - Good protection, may need tuning
- **50-69%** - Moderate protection, review rules
- **<50%** - Poor protection, immediate attention needed

## JSON Export Format

```json
{
  "configuration": {
    "target_url": "https://example.com",
    "num_requests": 100,
    "concurrency": 10
  },
  "summary": {
    "total": 100,
    "blocked": 87,
    "allowed": 13,
    "errors": 0,
    "start_time": "2025-01-19T10:30:00",
    "end_time": "2025-01-19T10:30:12",
    "duration_seconds": 12.34
  },
  "response_codes": {
    "200": 13,
    "403": 87
  },
  "by_category": {
    "SQLi": {
      "sent": 21,
      "blocked": 18,
      "allowed": 3
    },
    ...
  }
}
```

## Requirements

- Python 3.6+
- `requests` library
- `urllib3` library

Install dependencies:
```bash
pip3 install requests urllib3
```

## Security Considerations

⚠️ **IMPORTANT**: This tool generates malicious traffic for testing purposes.

- Only use against systems you own or have explicit permission to test
- Do not use against production systems without approval
- WAF logs will contain malicious payloads - this is expected
- Some backend applications may log attack attempts
- Ensure proper authorization before running tests

## Interpreting WAF Logs

After running tests, check your WAF logs in:
- **AWS WAF Console** → Web ACLs → Logging
- **S3 Bucket** (if configured): `aws-waf-logs-{account-id}`
- **Elasticsearch** (if configured): `logs-aws.waf-default` index

Look for:
- Terminated requests (403 responses)
- Triggered rule names (e.g., `AWSManagedRulesCommonRuleSet`)
- Attack categories identified
- Any requests that were allowed through (200 responses)

## Customization

To add custom test cases, edit `waf-load-tester.py` and add to the relevant test arrays:

```python
CUSTOM_TESTS = [
    {
        'name': 'MY_CUSTOM_TEST',
        'method': 'GET',
        'path': '/api/test',
        'params': {'param': 'malicious_value'},
        'description': 'Description of what this tests'
    },
]
```

## Troubleshooting

### SSL Certificate Errors
The tool disables SSL verification by default for testing. If you need SSL verification:
```python
# Edit waf-load-tester.py, change:
verify=False  # to
verify=True
```

### Connection Timeouts
Increase timeout if your target is slow:
```bash
./waf-load-tester.py <url> -t 30  # 30 second timeout
```

### Rate Limiting
If seeing too many timeouts, reduce concurrency:
```bash
./waf-load-tester.py <url> -c 5  # Only 5 concurrent requests
```

## Best Practices

1. **Start Small** - Begin with Quick Test (100 requests) to establish baseline
2. **Monitor Resources** - Watch ALB and backend metrics during testing
3. **Review Logs** - Check WAF logs after each test to verify rule triggering
4. **Gradual Increase** - Increase load progressively (100 → 500 → 1000)
5. **Save Results** - Always use `-o` to save results for comparison
6. **Test Scenarios** - Run multiple tests to ensure consistent blocking

## Example Workflow

```bash
# 1. Baseline test
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 100 -c 10 -o baseline.json

# 2. Review results and WAF logs
cat baseline.json | jq '.summary'

# 3. If block rate is good (>85%), run heavier test
./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 500 -c 20 -o heavy.json

# 4. Compare results
diff <(jq '.by_category' baseline.json) <(jq '.by_category' heavy.json)
```

## License

This tool is for authorized security testing only. Use responsibly.
