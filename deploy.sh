#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$PROJECT_DIR/terraform"
APP_DIR="$PROJECT_DIR/application"
APP_ZIP="$PROJECT_DIR/application.zip"
SECRET_VARS_FILE=""
PLAN_FILE=""

cleanup() {
    if [[ -n "$SECRET_VARS_FILE" && -f "$SECRET_VARS_FILE" ]]; then
        rm -f "$SECRET_VARS_FILE"
    fi
    if [[ -n "$PLAN_FILE" && -f "$PLAN_FILE" ]]; then
        rm -f "$PLAN_FILE"
    fi
}
trap cleanup EXIT

echo "=========================================="
echo "  HIGHLY AVAILABLE 3-TIER WEBAPP"
echo "  AUTOMATED DEPLOYMENT"
echo "=========================================="

for cmd in aws terraform python3; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "ERROR: Required command not found: $cmd"
        exit 1
    }
done

[[ -d "$APP_DIR" ]] || { echo "ERROR: Application directory missing"; exit 1; }
[[ -f "$TF_DIR/main.tf" ]] || { echo "ERROR: Terraform configuration missing"; exit 1; }
[[ -f "$TF_DIR/terraform.tfvars" ]] || { echo "ERROR: terraform.tfvars missing"; exit 1; }
[[ -x "$APP_DIR/venv/bin/python" ]] || {
    echo "ERROR: Application virtual environment is missing."
    echo "Create it with:"
    echo "  python3 -m venv application/venv"
    echo "  application/venv/bin/pip install -r application/requirements.txt"
    exit 1
}

echo
echo "========== CHECKING APPLICATION DEPENDENCIES =========="
"$APP_DIR/venv/bin/python" -c \
    "from werkzeug.security import generate_password_hash; print('Werkzeug password hashing: available')"

echo
echo "========== CHECKING AWS IDENTITY =========="
ACTUAL_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
EXPECTED_ACCOUNT_ID="${EXPECTED_AWS_ACCOUNT_ID:-}"

if [[ -n "$EXPECTED_ACCOUNT_ID" && "$ACTUAL_ACCOUNT_ID" != "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "ERROR: AWS account mismatch."
    echo "Expected account: $EXPECTED_ACCOUNT_ID"
    echo "Actual account:   $ACTUAL_ACCOUNT_ID"
    exit 1
fi

echo "Active AWS account: $ACTUAL_ACCOUNT_ID"
aws sts get-caller-identity --output table

echo
echo "========== ADMINISTRATOR SETUP =========="
read -r -p "Administrator username: " ADMIN_USERNAME
[[ -n "$ADMIN_USERNAME" ]] || {
    echo "ERROR: Administrator username cannot be empty."
    exit 1
}

read -r -s -p "Administrator password (minimum 12 characters): " ADMIN_PASSWORD
echo
if (( ${#ADMIN_PASSWORD} < 12 )); then
    echo "ERROR: Use an administrator password with at least 12 characters."
    exit 1
fi

read -r -s -p "Confirm administrator password: " ADMIN_PASSWORD_CONFIRM
echo
if [[ "$ADMIN_PASSWORD" != "$ADMIN_PASSWORD_CONFIRM" ]]; then
    echo "ERROR: Passwords do not match."
    exit 1
fi
unset ADMIN_PASSWORD_CONFIRM

DB_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
APP_SECRET_KEY="$(python3 -c 'import secrets; print(secrets.token_urlsafe(48))')"

SECRET_VARS_FILE="$(mktemp "$TF_DIR/deployment-secrets.XXXXXX.tfvars.json")"
chmod 600 "$SECRET_VARS_FILE"

export DEPLOY_ADMIN_USERNAME="$ADMIN_USERNAME"
export DEPLOY_ADMIN_PASSWORD="$ADMIN_PASSWORD"
export DEPLOY_DB_PASSWORD="$DB_PASSWORD"
export DEPLOY_APP_SECRET_KEY="$APP_SECRET_KEY"

"$APP_DIR/venv/bin/python" - "$SECRET_VARS_FILE" <<'PYTHON'
import json
import os
import sys
from pathlib import Path
from werkzeug.security import generate_password_hash

values = {
    "db_password": os.environ["DEPLOY_DB_PASSWORD"],
    "app_secret_key": os.environ["DEPLOY_APP_SECRET_KEY"],
    "admin_username": os.environ["DEPLOY_ADMIN_USERNAME"],
    "admin_password_hash": generate_password_hash(
        os.environ["DEPLOY_ADMIN_PASSWORD"]
    ),
}
Path(sys.argv[1]).write_text(json.dumps(values) + "\n", encoding="utf-8")
PYTHON

unset DEPLOY_ADMIN_USERNAME DEPLOY_ADMIN_PASSWORD
unset DEPLOY_DB_PASSWORD DEPLOY_APP_SECRET_KEY
unset ADMIN_PASSWORD DB_PASSWORD APP_SECRET_KEY ADMIN_USERNAME

echo "Administrator password hash and application secrets prepared."
echo "Plaintext administrator password is not written to the application package."

echo
echo "========== BUILDING APPLICATION PACKAGE =========="
python3 - "$PROJECT_DIR" <<'PYTHON'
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
excluded_files = {".env", ".DS_Store"}

files = []
for path in app.rglob("*"):
    if not path.is_file():
        continue
    relative = path.relative_to(app)

    if any(part in excluded_dirs for part in relative.parts):
        continue
    if path.name in excluded_files or path.name.startswith(".env."):
        continue
    if path.suffix in {".pyc", ".log", ".pem", ".key", ".p12", ".pfx"}:
        continue

    files.append(path)

if not files:
    raise SystemExit("ERROR: No application files found.")

with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
    for path in sorted(files):
        archive.write(path, path.relative_to(app))

print(f"Created {output}")
print(f"Included files: {len(files)}")
PYTHON

cd "$TF_DIR"

echo
echo "========== TERRAFORM INIT =========="
terraform init -input=false

echo
echo "========== TERRAFORM VALIDATION =========="
terraform validate

PLAN_FILE="$TF_DIR/deployment-$(date +%Y%m%d-%H%M%S).tfplan"

echo
echo "========== GENERATING DEPLOYMENT PLAN =========="
terraform plan \
    -input=false \
    -var-file="$SECRET_VARS_FILE" \
    -out="$PLAN_FILE"

echo
echo "========== DEPLOYMENT PLAN REVIEW =========="
terraform show -no-color "$PLAN_FILE"

echo
echo "Review the plan carefully."
echo "This operation creates billable AWS resources."
echo "The saved Terraform plan can contain sensitive values."
echo

read -r -p 'Type DEPLOY to approve deployment: ' APPROVAL

if [[ "$APPROVAL" != "DEPLOY" ]]; then
    echo "Deployment cancelled. No resources were applied."
    echo "The temporary secrets file will be removed."
    exit 0
fi

echo
echo "========== APPLYING APPROVED TERRAFORM PLAN =========="
terraform apply -input=false "$PLAN_FILE"

echo
echo "========== DEPLOYMENT OUTPUTS =========="
terraform output -no-color

echo
echo "Deployment command completed."
echo "Temporary secrets file removed."
echo "Keep the administrator password safe; it cannot be retrieved from this script."
