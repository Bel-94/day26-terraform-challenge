# Day 26 — Build a Scalable Web Application with Auto Scaling on AWS using Terraform

Part of the **#30DayTerraformChallenge** series. This project graduates from static infrastructure to a production-grade, dynamic compute tier. Three AWS primitives; an EC2 Launch Template, an Application Load Balancer, and an Auto Scaling Group, are wired together into a cohesive, fully modular Terraform project that automatically scales with traffic.

---

## Table of Contents

- [What You Will Build](#what-you-will-build)
- [Architecture Overview](#architecture-overview)
- [Project Structure](#project-structure)
- [Prerequisites](#prerequisites)
- [Module Breakdown](#module-breakdown)
  - [EC2 Module](#ec2-module)
  - [ALB Module](#alb-module)
  - [ASG Module](#asg-module)
- [Environment Configuration](#environment-configuration)
- [Getting Started](#getting-started)
- [Deployment](#deployment)
- [Testing the Infrastructure](#testing-the-infrastructure)
- [Auto Scaling in Practice](#auto-scaling-in-practice)
- [Bonus — CloudWatch Dashboard](#bonus--cloudwatch-dashboard)
- [Cleanup](#cleanup)
- [Conclusion](#conclusion)
- [Connect With Me](#connect-with-me)

---

## What You Will Build

By the end of this project you will have:

- A live, load-balanced web application running on AWS
- An Auto Scaling Group that adds capacity when CPU climbs above 70% and releases it when CPU drops below 30%
- CloudWatch alarms wired directly to scaling policies, closing the feedback loop between infrastructure behaviour and compute capacity
- A CloudWatch dashboard giving a single-pane view of CPU utilisation and instance count
- Everything expressed through reusable, composable Terraform modules with remote state

---

## Architecture Overview

```
Internet
    │
    ▼
┌─────────────────────────────┐
│  Application Load Balancer  │  ← public subnets, port 80
│  (modules/alb)              │
└────────────┬────────────────┘
             │ forwards to target group
             ▼
┌─────────────────────────────┐
│    Auto Scaling Group       │  ← private/public subnets
│    (modules/asg)            │
│                             │
│  ┌──────────┐ ┌──────────┐  │
│  │  EC2 #1  │ │  EC2 #2  │  │  ← launched from Launch Template
│  └──────────┘ └──────────┘  │     (modules/ec2)
└─────────────────────────────┘
             │
             ▼
┌─────────────────────────────┐
│   CloudWatch Alarms         │
│   cpu_high  ≥ 70% → +1     │
│   cpu_low   ≤ 30% → -1     │
└─────────────────────────────┘
```

The data flow between modules:
- `module.ec2.launch_template_id` → consumed by `module.asg`
- `module.ec2.launch_template_version` → consumed by `module.asg`
- `module.alb.target_group_arn` → consumed by `module.asg.target_group_arns`

This means the ASG module is the consumer of both other modules' outputs, and neither the EC2 nor ALB modules know anything about each other; clean separation of concerns.

---

## Project Structure

```
day26-scalable-web-app/
├── modules/
│   ├── ec2/
│   │   ├── main.tf          # Launch Template + instance security group
│   │   ├── variables.tf
│   │   └── outputs.tf
│   ├── alb/
│   │   ├── main.tf          # ALB, target group, HTTP listener, request-count alarm
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── asg/
│       ├── main.tf          # ASG, scaling policies, CPU alarms, CloudWatch dashboard
│       ├── variables.tf
│       └── outputs.tf
├── envs/
│   └── dev/
│       ├── main.tf          # calls all three modules
│       ├── variables.tf
│       ├── outputs.tf
│       ├── terraform.tfvars          # your real values — gitignored
│       └── terraform.tfvars.example  # safe to commit — placeholders only
├── images/
├── backend.tf               # S3 remote state + DynamoDB locking
├── provider.tf              # AWS provider ~> 5.0
└── .gitignore
```

The three-module split is intentional:
- **ec2** — owns the compute definition (what runs)
- **alb** — owns the traffic entry point (how traffic arrives)
- **asg** — owns the scaling logic (how many run) and consumes outputs from both other modules

Nothing is hardcoded, every configurable value flows through variables.

---

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.5.0
- [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html) configured with appropriate permissions
- An AWS account with an existing VPC and at least two subnets in different Availability Zones
- An S3 bucket and DynamoDB table for remote state (update `backend.tf` with your values)

---

## Module Breakdown

### EC2 Module

**Location:** `modules/ec2/`

Provisions the EC2 Launch Template and the instance-level security group.

| Variable | Description | Default |
|---|---|---|
| `ami_id` | AMI ID for instances | required |
| `instance_type` | EC2 instance type | `t3.micro` |
| `key_name` | SSH key pair name | `null` |
| `environment` | Deployment environment (dev/staging/production) | required |
| `tags` | Additional resource tags | `{}` |

`ami_id` has no default because it is region-specific, you must supply the correct Amazon Linux 2023 AMI for your region. `key_name` defaults to `null` because SSH access is optional in dev.

The user data script installs Apache httpd and writes a simple HTML page confirming the environment:

```bash
#!/bin/bash
yum update -y
yum install -y httpd
systemctl start httpd
systemctl enable httpd
echo "<h1>Deployed with Terraform — environment: dev</h1>" > /var/www/html/index.html
```

**Outputs:** `launch_template_id`, `launch_template_version`, `security_group_id`

---

### ALB Module

**Location:** `modules/alb/`

Provisions the Application Load Balancer, target group, HTTP listener, ALB security group, and a bonus CloudWatch alarm for high request counts.

| Variable | Description | Default |
|---|---|---|
| `name` | Name prefix for ALB resources | required |
| `vpc_id` | VPC to deploy into | required |
| `subnet_ids` | Public subnet IDs (min 2 AZs) | required |
| `environment` | Deployment environment | required |
| `tags` | Additional resource tags | `{}` |

All variables are required with no defaults because the ALB is fundamentally tied to your network topology, there is no sensible generic value for a VPC ID or subnet list.

The health check is configured to hit `GET /` and expect HTTP 200, with a 30s interval and 2 consecutive successes required before an instance is marked healthy.

**Outputs:** `alb_dns_name`, `target_group_arn`, `alb_security_group_id`

---

### ASG Module

**Location:** `modules/asg/`

Provisions the Auto Scaling Group, attaches it to the ALB target group, defines CPU-based scaling policies, CloudWatch alarms, and the bonus CloudWatch dashboard.

| Variable | Description | Default |
|---|---|---|
| `launch_template_id` | ID from ec2 module output | required |
| `launch_template_version` | Version from ec2 module output | `$Latest` |
| `subnet_ids` | Subnet IDs for instances | required |
| `target_group_arns` | ARNs from alb module output | required |
| `min_size` | Minimum instance count | `1` |
| `max_size` | Maximum instance count | `4` |
| `desired_capacity` | Starting instance count | `2` |
| `cpu_scale_out_threshold` | CPU % to trigger scale-out | `70` |
| `cpu_scale_in_threshold` | CPU % to trigger scale-in | `30` |
| `environment` | Deployment environment | required |
| `tags` | Additional resource tags | `{}` |

`health_check_type = "ELB"` is critical — it tells the ASG to use the ALB's health checks rather than basic EC2 status checks. Without it, an instance with a crashed web server would still be considered healthy by the ASG (EC2 is running, just the app is broken), and the ASG would never replace it.

**Outputs:** `asg_name`, `asg_arn`, `scale_out_policy_arn`, `scale_in_policy_arn`

---

## Environment Configuration

### Setting Up Your tfvars

The `terraform.tfvars` file contains real AWS resource IDs and is gitignored. A safe example file is provided instead.

Copy the example and fill in your values:

```bash
cp envs/dev/terraform.tfvars.example envs/dev/terraform.tfvars
```

`envs/dev/terraform.tfvars.example`:

```hcl
app_name           = "web-challenge-day26"
environment        = "dev"
ami_id             = "<ami-id>"                                              # find yours: https://aws.amazon.com/amazon-linux-2/release-notes/
vpc_id             = "<vpc-id>"                                              # aws ec2 describe-vpcs
public_subnet_ids  = ["<public-subnet-id-az1>", "<public-subnet-id-az2>"]   # minimum two AZs for ALB
private_subnet_ids = ["<private-subnet-id-az1>", "<private-subnet-id-az2>"] # use public subnets if no private subnets exist
min_size           = 1
max_size           = 4
desired_capacity   = 2
```

To find your VPC and subnet IDs:

```bash
# List VPCs
aws ec2 describe-vpcs --query "Vpcs[*].{VpcId:VpcId,IsDefault:IsDefault,CIDR:CidrBlock}" --output table

# List subnets in your VPC
aws ec2 describe-subnets --filters "Name=vpc-id,Values=<your-vpc-id>" \
  --query "Subnets[*].{SubnetId:SubnetId,AZ:AvailabilityZone,Public:MapPublicIpOnLaunch}" --output table
```

### Remote State (backend.tf)

Update `backend.tf` with your S3 bucket name and DynamoDB table before running `terraform init`:

```hcl
terraform {
  backend "s3" {
    bucket         = "your-terraform-state-bucket"
    key            = "day26/scalable-web-app/dev/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-state-locks"
    encrypt        = true
  }
}
```

---

## Getting Started

```bash
cd envs/dev
terraform init
```

![Terraform Init](../../images/terraform-init.png)

```bash
terraform validate
terraform plan
```

![Terraform Plan](../../images/terraform-plan.png)

---

## Deployment

```bash
terraform apply
```

![Terraform Apply](../../images/terraform-apply.png)

After apply completes, retrieve the ALB DNS name:

```bash
terraform output alb_dns_name
```

Open the URL in your browser, you should see the Terraform deployment confirmation page served through the Application Load Balancer:

![Browser Output](../../images/browser-output.png)

---

## Testing the Infrastructure

### Test 1 — ALB returns HTTP 200 and correct content

```powershell
$r = Invoke-WebRequest -Uri "http://<your-alb-dns-name>" -UseBasicParsing
Write-Host "HTTP Status: $($r.StatusCode)"
Write-Host "Content match: $($r.Content -match 'Terraform')"
```

![ALB Serves Status 200](../../images/alb-serves-status-200.png)

Expected: `HTTP Status: 200` and `Content match: True`

---

### Test 2 — Target group shows healthy instances

```powershell
aws elbv2 describe-target-health --target-group-arn <your-target-group-arn> --query "TargetHealthDescriptions[*].{Instance:Target.Id,Port:Target.Port,State:TargetHealth.State}" --output table
```

![Healthy Instances — Desired State 2](../../images/healthy-instances-desiredstate=2.png)

Expected: both instances showing `healthy`

---

### Test 3 — Manually trigger scale-out and verify ASG responds

```powershell
# Trigger scale-out
aws autoscaling execute-policy --auto-scaling-group-name web-asg-dev --policy-name web-scale-out-dev --no-honor-cooldown

# Check desired capacity climbed
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names web-asg-dev --query "AutoScalingGroups[0].{Min:MinSize,Max:MaxSize,Desired:DesiredCapacity}" --output table
```

![Set Desired to 2](../../images/set-desired-to-2.png)

```powershell
# Scale back in
aws autoscaling execute-policy --auto-scaling-group-name web-asg-dev --policy-name web-scale-in-dev --no-honor-cooldown
```

![Healthy Instance — Desired State 1](../../images/healthy-instance-desiredstate=1.png)

---

## Auto Scaling in Practice

### How the three modules collaborate

The ASG module is the integration point — it consumes outputs from both other modules:

```hcl
module "asg" {
  launch_template_id      = module.ec2.launch_template_id      # from ec2 module
  launch_template_version = tostring(module.ec2.launch_template_version)
  target_group_arns       = [module.alb.target_group_arn]      # from alb module
  ...
}
```

`target_group_arns` is the wire that connects the ALB and ASG; without it, instances launch but never receive traffic from the load balancer. The ALB has no idea the ASG exists; it only knows about the target group. The ASG registers its instances into that target group automatically.

### What happens when CPU exceeds 70%

1. CloudWatch collects `CPUUtilization` from the ASG every 120 seconds
2. After 2 consecutive periods above 70%, the `cpu_high` alarm transitions to `ALARM`
3. The alarm action fires `aws_autoscaling_policy.scale_out` — `ChangeInCapacity +1`
4. The ASG launches a new instance from the Launch Template
5. The instance runs user data, starts httpd, and registers with the target group
6. The ALB health check hits `GET /` — after 2 healthy responses the instance enters rotation
7. A 300s cooldown prevents further scale-out actions until the new instance stabilises

### What breaks without `health_check_type = "ELB"`

Without it the ASG uses EC2 health checks only — meaning it checks whether the virtual machine is running, not whether the application inside it is serving traffic. A crashed httpd process would leave the instance in rotation indefinitely, serving errors to users, while the ASG considers it perfectly healthy and never replaces it.

---

## Bonus — CloudWatch Dashboard

A CloudWatch dashboard is provisioned automatically by the ASG module, giving a single-pane view of CPU utilisation and in-service instance count:

```hcl
resource "aws_cloudwatch_dashboard" "web" {
  dashboard_name = "web-asg-dev"
  dashboard_body = jsonencode({
    widgets = [
      { type = "metric", properties = { title = "CPU Utilization", region = "us-east-1", ... }},
      { type = "metric", properties = { title = "ASG Instance Count", region = "us-east-1", ... }}
    ]
  })
}
```

Access it at: `AWS Console → CloudWatch → Dashboards → web-asg-dev`

An ALB request-count alarm is also provisioned in the ALB module, it fires when `RequestCountPerTarget` exceeds 1000 requests per minute, giving you a traffic-based signal to complement the CPU-based scaling:

```hcl
resource "aws_cloudwatch_metric_alarm" "high_request_count" {
  alarm_name  = "web-challenge-day26-high-requests-dev"
  metric_name = "RequestCountPerTarget"
  threshold   = 1000
  ...
}
```

---

## Cleanup

EC2 instances and ALBs accumulate charges even when idle. Destroy all resources after verifying:

```bash
cd envs/dev
terraform destroy
```

`force_delete = true` is set on the ASG for non-production environments so `terraform destroy` does not hang waiting for instances to drain gracefully.

---

## Conclusion

This project demonstrates how three focused Terraform modules can be composed into a production-grade, self-healing web application tier. The key takeaways are:

- **Module boundaries matter** — each module owns one concern (compute definition, traffic routing, scaling logic) and exposes only what other modules need through outputs
- **`health_check_type = "ELB"`** is not optional in a real system — it closes the loop between application health and infrastructure decisions
- **CloudWatch alarms are the brain** — without them the ASG is just a fixed-size instance group; the alarms are what make it truly elastic
- **Remote state with locking** ensures that collaborative or automated deployments never corrupt your infrastructure state
- **Gitignoring tfvars** and committing a `.tfvars.example` instead is a simple but important habit — real resource IDs and environment-specific values should never land in version control

---

## Connect With Me

If you found this project helpful, follow along for more Terraform, AWS, and cloud infrastructure content:

- 📝 **Medium** — [medium.com/@ntinyaribelinda](https://medium.com/@ntinyaribelinda)
- 💼 **LinkedIn** — [linkedin.com/in/belinda-ntinyari](https://www.linkedin.com/in/belinda-ntinyari/)

I publish deep-dives, tutorials, and challenge write-ups regularly. Drop a comment, share the post, or connect — I'd love to hear how your own Terraform journey is going. 🚀

---

*Part of the [#30DayTerraformChallenge](https://github.com/search?q=%2330DayTerraformChallenge) series — building real AWS infrastructure with Terraform, one day at a time.*

`#Terraform` `#AWS` `#AutoScaling` `#IaC` `#30DayTerraformChallenge` `#AWSUserGroupKenya` `#EveOps`
