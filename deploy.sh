#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$PROJECT_DIR/terraform"
APP_DIR="$PROJECT_DIR/application"
APP_ZIP="$PROJECT_DIR/application.zip"

echo "=========================================="
echo "  HIGHLY AVAILABLE 3-TIER WEBAPP"
echo "  AUTOMATED DEPLOYMENT"
echo "=========================================="

# 1. Check required tools and files
for cmd in aws terraform python3; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "ERROR: Required command not found: $cmd"
        exit 1
    }
done

[[ -d "$APP_DIR" ]] || { echo "ERROR: Application directory missing"; exit 1; }
[[ -f "$TF_DIR/main.tf" ]] || { echo "ERROR: Terraform configuration missing"; exit 1; }
[[ -f "$TF_DIR/terraform.tfvars" ]] || { echo "ERROR: terraform.tfvars missing"; exit 1; }

# 2. Verify AWS credentials
echo
echo "========== CHECKING AWS IDENTITY =========="

EXPECTED_ACCOUNT_ID="441627938502"
ACTUAL_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

if [[ "$ACTUAL_ACCOUNT_ID" != "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "ERROR: AWS account mismatch."
    echo "Expected: $EXPECTED_ACCOUNT_ID"
    echo "Actual:   $ACTUAL_ACCOUNT_ID"
    exit 1
fi

echo "AWS account verified: $ACTUAL_ACCOUNT_ID"
aws sts get-caller-identity --output table

# 3. Build a fresh application ZIP
echo
echo "========== BUILDING APPLICATION PACKAGE =========="

python3 - "$PROJECT_DIR" <<'PY'
import sys
import zipfile
from pathlib import Path

root = Path(sys.argv[1])
app = root / "application"
output = root / "application.zip"

excluded_dirs = {
    ".git", ".venv", "venv", "__pycache__",
    "instance", "node_modules"
}

excluded_files = {
    ".env", ".DS_Store"
}

files = []

for path in app.rglob("*"):
    if not path.is_file():
        continue

    relative = path.relative_to(app)

    if any(part in excluded_dirs for part in relative.parts):
        continue

    if path.name in excluded_files:
        continue

    if path.name.startswith(".env.") or path.suffix in {
        ".pyc", ".log", ".pem", ".key", ".p12", ".pfx"
    }:
        continue

    files.append(path)

if not files:
    raise SystemExit("ERROR: No application files found.")

with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
    for path in sorted(files):
        archive.write(path, path.relative_to(app))

print(f"Created {output}")
print(f"Included files: {len(files)}")
PY

# 4. Initialize Terraform
echo
echo "========== TERRAFORM INIT =========="
cd "$TF_DIR"
terraform init -input=false

# 5. Validate Terraform
echo
echo "========== TERRAFORM VALIDATION =========="
terraform validate

# 6. Create a fresh deployment plan
PLAN_FILE="$TF_DIR/deployment-$(date +%Y%m%d-%H%M%S).tfplan"

echo
echo "========== GENERATING DEPLOYMENT PLAN =========="
terraform plan -input=false -out="$PLAN_FILE"

# 7. Display plan for review
echo
echo "========== DEPLOYMENT PLAN REVIEW =========="
terraform show -no-color "$PLAN_FILE"

echo
echo "Review the plan carefully."
echo "This operation can create billable AWS resources."
echo

read -r -p 'Type DEPLOY to approve deployment: ' APPROVAL

if [[ "$APPROVAL" != "DEPLOY" ]]; then
    echo "Deployment cancelled. No resources were applied."
    echo "Saved plan: $PLAN_FILE"
    exit 0
fi

# 8. Apply approved plan
echo
echo "========== APPLYING TERRAFORM PLAN =========="
terraform apply -input=false "$PLAN_FILE"

# 9. Show deployment outputs
echo
echo "========== DEPLOYMENT OUTPUTS =========="
terraform output -no-color

echo
echo "Deployment command completed."
