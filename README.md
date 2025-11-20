# AWS WAF to Elastic Agent Integration (POC/Demo)

Simple shell scripts to configure AWS WAF logging to forward to Elastic Agent using Elastic's AWS Integration.

## Overview

This setup:
1. Enables AWS WAF logging to S3
2. Creates IAM role for Elastic to access S3
3. Provides configuration for Elastic AWS integration

**No Lambda, no Kinesis Firehose** - uses Elastic's native AWS S3 integration!

## Prerequisites

- AWS CLI installed and configured
- AWS account with Application Load Balancer (ALB)
- WAF Web ACL (we can create one if you don't have it)
- Elastic Stack (Cloud or Self-managed)
- Elastic Agent deployed in AWS
- Permissions: WAF, S3, IAM

## Quick Start

### Option 1: Interactive Setup

```bash
chmod +x *.sh
./quickstart.sh
```

Follow the prompts to configure everything automatically.

### Option 2: Manual Setup

#### 1. Create WAF (if you don't have one)

List your ALBs:
```bash
./list-albs.sh --region us-east-1
```

Create WAF and attach to ALB:
```bash
./create-waf.sh \
  --region us-east-1 \
  --alb-arn arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/my-alb/abc123 \
  --acl-name my-waf-acl
```

#### 2. List Web ACLs (if you already have WAF)

```bash
./list-web-acls.sh --region us-east-1
```

#### 3. Run Logging Setup

```bash
./setup.sh \
  --region us-east-1 \
  --web-acl-arn arn:aws:wafv2:us-east-1:123456789:regional/webacl/my-acl/abc123
```

Optional parameters:
- `--bucket-name my-bucket` - Custom S3 bucket name
- `--role-name MyRole` - Custom IAM role name

#### 4. Verify Setup

```bash
./verify.sh \
  --region us-east-1 \
  --web-acl-arn arn:aws:wafv2:us-east-1:123456789:regional/webacl/my-acl/abc123
```

## Configure Elastic Integration

After running the setup, configure Elastic:

### In Kibana

1. Go to **Fleet** > **Integrations** > **AWS**
2. Click **Add AWS**
3. Configure the integration:

   **Collection method:** S3

   **Bucket ARN:** `arn:aws:s3:::aws-waf-logs-<account-id>`

   **Role ARN:** `arn:aws:iam::<account-id>:role/ElasticWAFLogsRole`

   **Region:** Your AWS region

4. Update IAM role trust policy with Elastic External ID:

```bash
aws iam update-assume-role-policy \
  --role-name ElasticWAFLogsRole \
  --policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Principal": {"AWS": "arn:aws:iam::YOUR_ACCOUNT:root"},
      "Action": "sts:AssumeRole",
      "Condition": {
        "StringEquals": {"sts:ExternalId": "YOUR_ELASTIC_EXTERNAL_ID"}
      }
    }]
  }'
```

Get the External ID from your Elastic deployment or Fleet AWS integration setup.

## Testing

1. **Generate Traffic:** Send requests to your WAF-protected application
2. **Wait 5-15 minutes:** WAF logs are batched
3. **Check S3:**
   ```bash
   aws s3 ls s3://aws-waf-logs-<account-id>/ --recursive
   ```
4. **Check Kibana:** Go to Discover and look for `aws.waf` logs

## What Gets Created

| Resource | Name | Purpose |
|----------|------|---------|
| Web ACL | `my-waf-acl` (or custom) | WAF rules protecting your ALB |
| S3 Bucket | `aws-waf-logs-<account-id>` | Stores WAF logs |
| IAM Role | `ElasticWAFLogsRole` | Allows Elastic to read S3 |
| WAF Logging | N/A | Sends logs to S3 |

## WAF Log Format

Logs contain:
- **timestamp** - When request occurred
- **action** - ALLOW, BLOCK, COUNT, CAPTCHA
- **httpRequest** - Request details (method, URI, headers)
- **terminatingRuleId** - Rule that matched
- **rateBasedRuleList** - Rate-based rules triggered
- **ruleGroupList** - All rule groups evaluated

Example:
```json
{
  "timestamp": 1699564800000,
  "formatVersion": 1,
  "webaclId": "arn:aws:wafv2:...",
  "action": "BLOCK",
  "httpRequest": {
    "clientIp": "1.2.3.4",
    "country": "US",
    "uri": "/api/endpoint",
    "method": "POST"
  },
  "terminatingRuleId": "SQLInjection"
}
```

## Troubleshooting

### No logs in S3
- Wait 5-15 minutes (WAF batches logs)
- Generate traffic to WAF-protected resources
- Check WAF is attached to ALB/API Gateway/CloudFront
- Verify bucket policy: `aws s3api get-bucket-policy --bucket aws-waf-logs-<id>`

### Elastic not ingesting
- Verify External ID in IAM role trust policy
- Check Elastic agent can reach S3 (network/security groups)
- Review Fleet agent logs for errors
- Test IAM role: `aws sts assume-role --role-arn <role> --role-session-name test --external-id <id>`

### Permission errors
Required AWS permissions:
```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": [
      "wafv2:PutLoggingConfiguration",
      "wafv2:GetLoggingConfiguration",
      "s3:CreateBucket",
      "s3:PutBucketPolicy",
      "iam:CreateRole",
      "iam:PutRolePolicy"
    ],
    "Resource": "*"
  }]
}
```

## Cleanup

Remove everything:

```bash
# 1. Disable WAF logging
aws wafv2 delete-logging-configuration \
  --resource-arn <web-acl-arn> \
  --region <region>

# 2. Disassociate WAF from ALB
aws wafv2 disassociate-web-acl \
  --resource-arn <alb-arn> \
  --region <region>

# 3. Delete Web ACL
aws wafv2 delete-web-acl \
  --name my-waf-acl \
  --scope REGIONAL \
  --id <web-acl-id> \
  --lock-token <lock-token> \
  --region <region>

# 4. Delete S3 bucket and contents
aws s3 rb s3://aws-waf-logs-<account-id> --force

# 5. Delete IAM role
aws iam delete-role-policy \
  --role-name ElasticWAFLogsRole \
  --policy-name ElasticS3Access

aws iam delete-role --role-name ElasticWAFLogsRole
```

## Cost Estimate (POC)

For a typical POC with moderate traffic:

- **S3 Storage:** $0.023/GB/month (~$0.50/month for 20GB)
- **S3 Requests:** Minimal ($0.01/month)
- **Data Transfer:** Free (same region)
- **WAF:** No additional cost for logging

**Total: < $5/month**

## Scripts

| Script | Description |
|--------|-------------|
| `quickstart.sh` | Interactive setup wizard (handles everything) |
| `create-waf.sh` | Create WAF Web ACL and attach to ALB |
| `list-albs.sh` | List Application Load Balancers |
| `list-web-acls.sh` | List existing Web ACLs |
| `setup.sh` | Configure WAF logging to S3 for Elastic |
| `verify.sh` | Verify the setup is working |

## Architecture

```
┌──────────────┐
│  AWS WAF     │
│  (Web ACL)   │
└──────┬───────┘
       │ Logs (5-15 min batching)
       ▼
┌──────────────┐
│  S3 Bucket   │
│  aws-waf-    │
│  logs-*      │
└──────┬───────┘
       │ Elastic polls S3
       ▼
┌──────────────┐
│  Elastic     │
│  Agent       │
│  (AWS Integ) │
└──────┬───────┘
       │
       ▼
┌──────────────┐
│  Elastic     │
│  Stack       │
│  (Kibana)    │
└──────────────┘
```

## Additional Resources

- [AWS WAF Logging](https://docs.aws.amazon.com/waf/latest/developerguide/logging.html)
- [Elastic AWS Integration](https://www.elastic.co/guide/en/integrations/current/aws.html)
- [WAF Log Format](https://docs.aws.amazon.com/waf/latest/developerguide/logging-format.html)
