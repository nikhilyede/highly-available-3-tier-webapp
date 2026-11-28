# Deployment Guide

## 1. Purpose and Safety

This guide documents the project deployment workflow. It is intended for a carefully reviewed deployment or rebuild, not an instruction to recreate or modify an existing AWS environment blindly.

Before running Terraform, confirm the AWS account, region, credentials, state file, and existing resources. Do not apply or destroy infrastructure without reviewing the plan and obtaining the required authorization.

## 2. Prerequisites

- An AWS account with appropriate permissions.
- AWS CLI installed and configured.
- Terraform installed.
- Python 3 installed.
- Access to the intended AWS region (`us-east-1`).
- The correct Terraform state or an approved state-recovery plan.
- A securely stored RDS master password.
- Access to the S3 artifact bucket and required AWS resources.

Verify the active identity and region:

```bash
aws sts get-caller-identity
aws configure get region
```

Do not continue if the returned AWS account or region is unexpected.

## 3. Application Package

The EC2 deployment workflow uses an application ZIP artifact uploaded to Amazon S3.

Run the following from the repository root to create a package while excluding local environments, secrets, caches, logs, and generated archives:

```bash
python3 - <<'PY'
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED

source = Path("application")
output = Path("application.zip")

excluded_dirs = {
    "venv", ".venv", "__pycache__", ".git",
    "instance", "backups", ".pytest_cache"
}

with ZipFile(output, "w", ZIP_DEFLATED) as archive:
    for path in sorted(source.rglob("*")):
        if not path.is_file():
            continue

        relative = path.relative_to(source)

        if any(part in excluded_dirs for part in relative.parts):
            continue
        if path.name.startswith(".env"):
            continue
        if path.suffix in {
            ".pyc", ".log", ".zip", ".tar", ".gz",
            ".pem", ".key"
        }:
            continue

        archive.write(path, Path("application") / relative)

print(f"Created {output}")
PY
```

Inspect the archive before uploading:

```bash
unzip -l application.zip
```

Confirm that it does not contain `.env` files, credentials, private keys, virtual environments, or local runtime data.

## 4. Terraform Inputs

The root Terraform configuration declares these important inputs:

| Variable | Purpose |
|---|---|
| `aws_region` | AWS deployment region |
| `db_password` | RDS master password for new database creation |
| `db_snapshot_identifier` | Optional existing RDS snapshot to restore |
| `final_snapshot_identifier` | Optional final snapshot identifier during intentional RDS deletion |
| `alarm_sns_topic_arn` | SNS topic ARN for the CloudWatch alarm action |

Use a local `terraform.tfvars` file for required values. Never commit it.

Example for a new database:

```hcl
aws_region = "us-east-1"
db_password = "REPLACE_WITH_SECURE_PASSWORD"
db_snapshot_identifier = null
final_snapshot_identifier = null
alarm_sns_topic_arn = ""
```

For snapshot restoration, set `db_snapshot_identifier` to the verified snapshot identifier. When restoring, the database name, username, and password are inherited from the snapshot rather than supplied as new database creation settings.

The application's Systems Manager SecureString database password must match the credentials that work with the restored database.

## 5. Initialize and Validate Terraform

First inspect the existing Terraform directory and state. Do not delete or replace an existing state file.

```bash
cd terraform

terraform version
terraform init
terraform fmt -check -recursive
terraform validate
```

`terraform init` configures the working directory and providers. It does not itself authorize infrastructure changes. Use the intended backend and state before proceeding.

## 6. Review the Deployment Plan

```bash
terraform plan -out=deployment.tfplan
terraform show deployment.tfplan
```

Review all proposed resource creations, modifications, replacements, and deletions.

Do not apply a plan that unexpectedly replaces or destroys existing resources. Confirm database snapshot settings and all resource identifiers.

Only apply a reviewed and authorized plan:

```bash
terraform apply deployment.tfplan
```

Terraform state and plan files can contain sensitive information. Keep them encrypted where backed up and excluded from Git.

## 7. Existing CloudWatch Alarm

The `High CPU Usage` alarm existed before being declared in Terraform.

If the alarm is not already tracked in the active Terraform state, back up that state and import the existing alarm:

```bash
terraform state list
terraform import aws_cloudwatch_metric_alarm.high_cpu "High CPU Usage"
```

Do not import an alarm that is already tracked. Import only against the intended AWS account and state. Review a fresh Terraform plan after importing.

## 8. Application Verification

After an authorized deployment, verify:

- ALB target group reports healthy targets.
- `/health` returns a healthy response.
- `/` loads the CloudOps dashboard.
- `/tasks` loads the Task Manager.
- Task creation and updates persist in MySQL.
- `/api/aws/overview?region=all` returns monitoring information.
- CloudWatch alarm information is visible.
- Application instances can retrieve required parameters and artifacts.

## 9. Operational Safety

- Verify AWS account and region before every deployment operation.
- Inspect Terraform state and plans before applying.
- Back up Terraform state securely before imports or destructive changes.
- Never commit secrets, Terraform state, variable files, or plan files.
- Verify RDS snapshots before deleting database resources.
- Identify manually created resources that Terraform does not manage.
- Do not run `terraform destroy` without a verified recovery plan and explicit authorization.

A complete fresh deployment and database snapshot restoration have not yet been verified end to end. Treat this guide as the documented workflow until that testing is completed.
