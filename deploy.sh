#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$PROJECT_DIR/terraform"
APP_DIR="$PROJECT_DIR/application"
AWS_REGION="${AWS_REGION:-us-east-1}"
EXPECTED_ACCOUNT_ID="${EXPECTED_AWS_ACCOUNT_ID:-}"
SECRET_VARS_FILE=""
PLAN_FILE=""

cleanup() {
    [[ -z "$SECRET_VARS_FILE" || ! -f "$SECRET_VARS_FILE" ]] || rm -f -- "$SECRET_VARS_FILE"
    [[ -z "$PLAN_FILE" || ! -f "$PLAN_FILE" ]] || rm -f -- "$PLAN_FILE"
}
trap cleanup EXIT

echo "=========================================="
echo "  HIGHLY AVAILABLE 3-TIER WEBAPP"
echo "  SAFE AUTOMATED DEPLOYMENT"
echo "=========================================="

for cmd in aws terraform python3; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "ERROR: Required command not found: $cmd"
        exit 1
    }
done

[[ -f "$TF_DIR/main.tf" && -f "$TF_DIR/terraform.tfvars" ]] || {
    echo "ERROR: Terraform configuration or terraform.tfvars missing."
    exit 1
}
[[ -x "$APP_DIR/venv/bin/python" ]] || {
    echo "ERROR: Application virtual environment missing."
    exit 1
}

echo
echo "========== VERIFY AWS ACCOUNT =========="
ACTUAL_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text --region "$AWS_REGION")"

if [[ -n "$EXPECTED_ACCOUNT_ID" && "$ACTUAL_ACCOUNT_ID" != "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "ERROR: AWS account mismatch."
    exit 1
fi

echo "Verified AWS account: $ACTUAL_ACCOUNT_ID"
echo "Region: $AWS_REGION"

echo
echo "========== CHECK APPLICATION DEPENDENCIES =========="
"$APP_DIR/venv/bin/python" -c \
    "from werkzeug.security import generate_password_hash; print('Werkzeug: available')"

echo
echo "========== CHECK SSM CREDENTIALS =========="

SECRET_VARS_FILE="$(mktemp "$TF_DIR/deployment-secrets.XXXXXX.tfvars.json")"
chmod 600 "$SECRET_VARS_FILE"

"$APP_DIR/venv/bin/python" - "$SECRET_VARS_FILE" "$AWS_REGION" <<'PYTHON'
import getpass
import json
import secrets
import subprocess
import sys
from pathlib import Path
from werkzeug.security import generate_password_hash

def prompt_input(message):
    with open("/dev/tty", "w") as tty:
        tty.write(message)
        tty.flush()
    with open("/dev/tty", "r") as tty:
        answer = tty.readline()
    if not answer:
        raise SystemExit("ERROR: Unable to read terminal input.")
    return answer.rstrip("\\r\\n")

output = Path(sys.argv[1])
region = sys.argv[2]

parameters = {
    "db_password": "/ha-3tier-webapp/database/password",
    "app_secret_key": "/ha-3tier-webapp/app/secret-key",
    "admin_username": "/ha-3tier-webapp/app/admin-username",
    "admin_password_hash": "/ha-3tier-webapp/app/admin-password-hash",
}

existing = {}
missing = []

for key, name in parameters.items():
    result = subprocess.run(
        ["aws", "ssm", "get-parameter", "--name", name,
         "--with-decryption", "--region", region, "--output", "json"],
        text=True, capture_output=True
    )

    if result.returncode:
        if "ParameterNotFound" in result.stderr:
            missing.append(key)
            continue
        raise SystemExit(f"ERROR: Cannot verify {name}: {result.stderr.strip()}")

    try:
        existing[key] = json.loads(result.stdout)["Parameter"]["Value"]
    except (KeyError, ValueError):
        raise SystemExit(f"ERROR: Invalid AWS response for {name}")

print(f"Found {len(existing)} of 4 SSM credentials.")

def get_admin_credentials(values, keys_to_create):
    if "admin_username" in keys_to_create:
        username = prompt_input("Administrator username: ").strip()
        if not username:
            raise SystemExit("ERROR: Username cannot be empty.")
        values["admin_username"] = username

    if "admin_password_hash" in keys_to_create:
        password = getpass.getpass("Administrator password (minimum 12 characters): ")
        if len(password) < 12:
            raise SystemExit("ERROR: Password must contain at least 12 characters.")
        confirmation = getpass.getpass("Confirm administrator password: ")
        if password != confirmation:
            raise SystemExit("ERROR: Passwords do not match.")
        values["admin_password_hash"] = generate_password_hash(password)
        del password, confirmation

def generate_missing(values, keys_to_create):
    if "db_password" in keys_to_create:
        values["db_password"] = secrets.token_urlsafe(24)
    if "app_secret_key" in keys_to_create:
        values["app_secret_key"] = secrets.token_urlsafe(48)
    get_admin_credentials(values, keys_to_create)

if len(existing) == 4:
    print("\nAll four credentials already exist.")
    print("1. Reuse all existing credentials")
    print("2. Recreate all four credentials")
    choice = prompt_input("Choose [1/2]: ").strip()

    if choice == "1":
        values = dict(existing)
        print("Existing credentials will be reused.")
    elif choice == "2":
        values = {}
        generate_missing(values, set(parameters))
        print("A completely new credential set has been prepared.")
    else:
        raise SystemExit("Deployment cancelled.")

elif len(existing) == 0:
    print("No credentials exist. A complete new set will be created.")
    values = {}
    generate_missing(values, set(parameters))

else:
    print("\nINCOMPLETE SSM CREDENTIAL SET")
    print("Existing parameters:")
    for key in existing:
        print(f"  {parameters[key]}")
    print("Missing parameters:")
    for key in missing:
        print(f"  {parameters[key]}")

    print("\n1. Complete missing credentials (preserve existing values)")
    print("2. Recreate all four credentials")
    print("3. Cancel deployment")
    choice = prompt_input("Choose [1/2/3]: ").strip()

    if choice == "1":
        values = dict(existing)
        generate_missing(values, set(missing))
        print("Existing credentials preserved; missing credentials prepared.")
    elif choice == "2":
        values = {}
        generate_missing(values, set(parameters))
        print("A completely new credential set has been prepared.")
    else:
        raise SystemExit("Deployment cancelled.")

if set(values) != set(parameters):
    raise SystemExit("ERROR: Credential set is incomplete. Deployment stopped.")

output.write_text(json.dumps(values) + "\n", encoding="utf-8")
print("Complete credential set prepared in a protected temporary file.")
PYTHON

echo
echo "========== BUILD APPLICATION PACKAGE =========="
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

print(f"Created application.zip with {len(files)} files.")
PYTHON

cd "$TF_DIR"

echo
echo "========== TERRAFORM INIT AND VALIDATION =========="
terraform init -input=false
terraform validate

echo
echo "========== RECONCILE SSM PARAMETERS WITH TERRAFORM STATE =========="

for entry in \
    "aws_ssm_parameter.db_password:/ha-3tier-webapp/database/password" \
    "aws_ssm_parameter.app_secret_key:/ha-3tier-webapp/app/secret-key" \
    "aws_ssm_parameter.admin_username:/ha-3tier-webapp/app/admin-username" \
    "aws_ssm_parameter.admin_password_hash:/ha-3tier-webapp/app/admin-password-hash"
do
    address="${entry%%:*}"
    parameter="${entry#*:}"

    if ! terraform state list | grep -Fxq "$address"; then
        echo "Importing existing parameter: $parameter"
        terraform import -input=false \
            -var-file="$SECRET_VARS_FILE" \
            "$address" "$parameter"
    else
        echo "Already tracked: $address"
    fi
done

PLAN_FILE="$TF_DIR/deployment-$(date +%Y%m%d-%H%M%S).tfplan"

echo
echo "========== GENERATE DEPLOYMENT PLAN =========="
terraform plan \
    -input=false \
    -var-file="$SECRET_VARS_FILE" \
    -out="$PLAN_FILE"

echo
echo "========== REVIEW DEPLOYMENT PLAN =========="
terraform show -no-color "$PLAN_FILE"

echo
echo "This operation may create billable AWS resources."
read -r -p 'Type DEPLOY to approve: ' APPROVAL

if [[ "$APPROVAL" != "DEPLOY" ]]; then
    echo "Deployment cancelled. No Terraform changes applied."
    exit 0
fi

echo
echo "========== APPLY APPROVED PLAN =========="
terraform apply -input=false "$PLAN_FILE"

echo
echo "========== DEPLOYMENT OUTPUTS =========="
terraform output -no-color

echo
echo "Deployment completed."
echo "Temporary credential file and plan will be removed."
echo "Keep your administrator password safe."
