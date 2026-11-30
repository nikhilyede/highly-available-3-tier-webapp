# On-Demand Deployment and Cleanup Guide

## Repository Setup

Clone the project from GitHub:

```bash
git clone https://github.com/nikhilyede/highly-available-3-tier-webapp.git
cd highly-available-3-tier-webapp
```



## 1. Purpose

This project uses AWS resources that can generate ongoing costs.

The recommended approach is to create the infrastructure only when a live demonstration is required and destroy it afterwards.

The GitHub repository remains available even when the AWS environment is deleted.

## 2. What gets created?

Terraform provisions the following infrastructure:

| Component | Purpose |
|---|---|
| VPC | Isolated AWS network |
| Internet Gateway | Internet connectivity for public subnets |
| Public subnets | Host the public load balancer and NAT Gateways |
| Application subnets | Host private EC2 application instances |
| Database subnets | Host the private RDS database |
| NAT Gateways | Allow private instances to access external services |
| Application Load Balancer | Distributes incoming application requests |
| EC2 Auto Scaling Group | Maintains application instance capacity |
| RDS MySQL | Stores application data |
| S3 | Stores the application deployment package |
| IAM | Controls application access to AWS services |
| Systems Manager | Stores sensitive application parameters |
| Security Groups | Control traffic between architecture tiers |

The design uses two Availability Zones.

## 3. Before deployment

Make sure:

- AWS CLI is configured.
- You are using the intended AWS account.
- Terraform and Python are installed.
- The project files are present.
- You have reviewed the expected AWS costs.
- No previous Terraform state or resources have been removed manually.

Check the AWS account:

```bash
aws sts get-caller-identity
```

Check the region:

```bash
aws configure get region
```

The Terraform configuration defaults to `us-east-1`.

## 4. Deploy

Run the following commands from the repository root.

During the first deployment, if the required credentials do not already exist in AWS Systems Manager Parameter Store (SSM), `deploy.sh` asks you to create an administrator username and password (minimum 12 characters) and confirm the password. Password input is hidden.

The script securely hashes your administrator password and automatically generates the database password and Flask session secret.

**Subsequent deployments:** If all four required SSM parameters exist, `deploy.sh` automatically reuses them without asking you to create new administrator credentials. If only some parameters exist, deployment stops and reports the missing parameters rather than silently replacing credentials.

The `destroy.sh` script preserves these credentials in SSM so they can be reused during a later deployment. The original administrator password cannot be retrieved because only its hash is stored.

Keep your administrator credentials safe. They are separate from your AWS and GitHub credentials.

Start the deployment:

```bash
./deploy.sh
```

The script packages the application and creates a Terraform plan.

Read the plan before approving it.

The script will request:

```text
Type DEPLOY to approve deployment:
```

Type `DEPLOY` only when you want to create the AWS resources.

If you do not approve, the script exits without applying the plan.

## 5. Access the application

After deployment, retrieve the application URL:

```bash
(cd terraform && terraform output -raw application_url)
```

Open the returned URL in your browser.

Add `/login` to the application URL to open the administrator login page. Sign in using the administrator username and password you entered during `./deploy.sh`. These are not your AWS or GitHub credentials. Keep them private.

The ALB currently uses HTTP. Avoid entering real or reused passwords until HTTPS and secure session-cookie settings are configured.

## 6. Verify the deployment

Useful checks include:

```bash
aws ec2 describe-instances \
  --filters "Name=tag:Project,Values=Highly-Available-3-Tier-WebApp" \
  --output table

aws elbv2 describe-load-balancers --output table
aws autoscaling describe-auto-scaling-groups --output table
aws rds describe-db-instances --output table
```

Also verify:

- The application URL opens.
- The load balancer reports healthy targets.
- The dashboard displays AWS monitoring information.
- The Task Manager can save and retrieve records.

## 7. Destroy the deployment

After the demonstration, run this command from the repository root:

```bash
./destroy.sh
```

The script creates and displays a destroy plan.

Before continuing, the script displays your active AWS account. Verify that it is the account containing this project.

For an additional account check, optionally set `EXPECTED_AWS_ACCOUNT_ID` to the AWS account ID you expect before running the cleanup script.

Review the plan carefully. It should identify the infrastructure managed by this project's Terraform state.

Approve only by typing:

```text
DESTROY
```

If you do not approve, the resources are not destroyed.

## 8. Database snapshot option

By default, the cleanup script does not retain a final RDS snapshot.

This permanently deletes the database and its data.

To retain a final snapshot:

```bash
./destroy.sh --snapshot
```

The script generates a unique snapshot name and passes it to Terraform.

A retained snapshot is not part of the destroyed infrastructure and can continue to incur storage charges.

## 9. After cleanup

The cleanup script checks for remaining project VPCs, load balancers, Auto Scaling Groups and RDS instances.

You should also check the AWS console for:

- NAT Gateways.
- Unassociated Elastic IP addresses.
- RDS snapshots.
- S3 buckets.
- CloudWatch log groups and alarms.
- Any resources created manually outside Terraform.

Do not assume that an empty Terraform state proves that every manually created AWS resource has been removed.

Check the AWS Billing console after cleanup. Billing updates may not appear immediately.

## 10. Important Terraform state rules

Terraform state is required to manage and destroy the infrastructure.

Do not:

- Delete `terraform/terraform.tfstate` manually.
- Delete the Terraform working directory while resources are running.
- Run `terraform destroy` from a different or empty state.
- Remove Terraform resources manually from AWS without reconciling the state.

Keep local state and plan files private. They may contain sensitive infrastructure information.

## 11. Troubleshooting

### AWS account mismatch

The scripts display the active AWS account. An optional expected-account guard is available by setting EXPECTED_AWS_ACCOUNT_ID.

Check:

```bash
aws sts get-caller-identity
```

### Terraform asks for a database password

The deployment script generates the database password automatically. If Terraform unexpectedly prompts for one, cancel and investigate the configuration rather than entering an arbitrary value.


For destroy, the cleanup script generates a temporary value if one is not already available.

### Application is not opening

Check:

- ALB state.
- Target group health.
- EC2 instance status.
- Application logs.
- Security group rules.
- Database connectivity.

### Destroy operation fails

Do not delete Terraform state.

Review the error, check for retained resources or deletion protection, and retry only after resolving the cause.

## 12. Operating principle

**Deploy when needed. Demonstrate. Destroy afterwards.**

This approach keeps the project available for GitHub review without requiring the complete AWS architecture to run continuously.
