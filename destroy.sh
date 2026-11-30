#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$PROJECT_DIR/terraform"
EXPECTED_ACCOUNT_ID="${EXPECTED_AWS_ACCOUNT_ID:-}"
AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_REGION
DB_IDENTIFIER="ha-3tier-webapp-mysql"

PLAN_FILE=""
SECRET_VARS_FILE=""
RESTORE_SSM=0
RESTORE_DB_PROTECTION=0
DESTROY_APPLIED=0

SSM_ENTRIES=(
    "aws_ssm_parameter.db_password:/ha-3tier-webapp/database/password"
    "aws_ssm_parameter.app_secret_key:/ha-3tier-webapp/app/secret-key"
    "aws_ssm_parameter.admin_username:/ha-3tier-webapp/app/admin-username"
    "aws_ssm_parameter.admin_password_hash:/ha-3tier-webapp/app/admin-password-hash"
)

restore_ssm_state() {
    local entry address parameter
    echo
    echo "========== RESTORING SSM TERRAFORM STATE =========="

    for entry in "${SSM_ENTRIES[@]}"; do
        address="${entry%%:*}"
        parameter="${entry#*:}"

        if ! terraform state list | grep -Fxq "$address"; then
            echo "Re-importing $parameter"
            if ! terraform import -input=false \
                -var-file="$SECRET_VARS_FILE" "$address" "$parameter"; then
                echo "WARNING: Could not re-import $parameter."
                echo "The parameter remains in AWS; state needs manual reconciliation."
            fi
        fi
    done
}

restore_db_protection() {
    local db_info db_status db_protection

    echo
    echo "========== RESTORING RDS DELETION PROTECTION =========="

    if ! db_info="$(aws rds describe-db-instances \
        --db-instance-identifier "$DB_IDENTIFIER" \
        --query 'DBInstances[0].[DBInstanceStatus,DeletionProtection]' \
        --output text 2>/dev/null)"; then
        echo "WARNING: Could not inspect the RDS instance."
        echo "Check RDS deletion protection manually."
        return 0
    fi

    read -r db_status db_protection <<< "$db_info"

    if [[ -z "$db_status" || "$db_status" == "None" || "$db_status" == "deleting" ]]; then
        echo "WARNING: RDS is absent or already deleting."
        echo "Deletion protection cannot be restored automatically."
        return 0
    fi

    if [[ "$db_protection" == "True" ]]; then
        echo "RDS deletion protection is already enabled."
        return 0
    fi

    if aws rds modify-db-instance \
        --db-instance-identifier "$DB_IDENTIFIER" \
        --deletion-protection \
        --apply-immediately; then
        if aws rds wait db-instance-available \
            --db-instance-identifier "$DB_IDENTIFIER"; then
            echo "RDS deletion protection restored."
        else
            echo "WARNING: Could not confirm RDS became available."
            echo "Verify deletion protection in AWS."
        fi
    else
        echo "WARNING: Could not re-enable RDS deletion protection."
        echo "Check the RDS instance manually."
    fi
}

cleanup() {
    if [[ "$DESTROY_APPLIED" == "0" && "$RESTORE_DB_PROTECTION" == "1" ]]; then
        restore_db_protection
    fi

    if [[ "$RESTORE_SSM" == "1" && "$DESTROY_APPLIED" == "0" && -n "$SECRET_VARS_FILE" && -f "$SECRET_VARS_FILE" ]]; then
        restore_ssm_state
    fi

    [[ -z "$PLAN_FILE" || ! -f "$PLAN_FILE" ]] || rm -f -- "$PLAN_FILE"
    [[ -z "$SECRET_VARS_FILE" || ! -f "$SECRET_VARS_FILE" ]] || rm -f -- "$SECRET_VARS_FILE"
}
trap cleanup EXIT

echo "=============================================="
echo "  HIGHLY AVAILABLE 3-TIER WEB APPLICATION"
echo "  INFRASTRUCTURE CLEANUP"
echo "=============================================="

for cmd in aws terraform python3; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "ERROR: Required command not found: $cmd"
        exit 1
    }
done

[[ -f "$TF_DIR/main.tf" ]] || {
    echo "ERROR: Terraform configuration not found."
    exit 1
}

cd "$TF_DIR"

echo
echo "========== VERIFY AWS ACCOUNT =========="
ACTUAL_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text --region "$AWS_REGION")"
aws sts get-caller-identity --output table

if [[ -n "$EXPECTED_ACCOUNT_ID" && "$ACTUAL_ACCOUNT_ID" != "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "ERROR: AWS account mismatch."
    exit 1
fi

if [[ -z "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "No optional account guard configured. Verify the account above."
fi

if ! terraform state list >/dev/null 2>&1; then
    echo "ERROR: Terraform state unavailable."
    exit 1
fi

if [[ -z "$(terraform state list)" ]]; then
    echo "No Terraform-managed resources found."
    exit 0
fi

echo
echo "========== DATABASE SNAPSHOT OPTION =========="
SNAPSHOT_ARGS=()
SNAPSHOT_ID=""

if [[ "${1:-}" == "--snapshot" ]]; then
    SNAPSHOT_ID="ha-3tier-webapp-final-$(date +%Y%m%d-%H%M%S)"
    SNAPSHOT_ARGS=(-var="final_snapshot_identifier=$SNAPSHOT_ID")
    echo "Final RDS snapshot: $SNAPSHOT_ID"
elif [[ -n "${1:-}" ]]; then
    echo "Usage: ./destroy.sh [--snapshot]"
    exit 1
else
    echo "No final snapshot. RDS data will be permanently deleted."
fi

export TF_VAR_db_password="${TF_VAR_db_password:-$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')}"

echo
echo "========== TERRAFORM INIT AND VALIDATION =========="
terraform init -input=false
terraform validate

echo
echo "========== READ EXISTING SSM CREDENTIALS =========="

SECRET_VARS_FILE="$(mktemp "$TF_DIR/destroy-secrets.XXXXXX.tfvars.json")"
chmod 600 "$SECRET_VARS_FILE"

python3 - "$SECRET_VARS_FILE" "$AWS_REGION" <<'PYTHON'
import json
import subprocess
import sys
from pathlib import Path

output = Path(sys.argv[1])
region = sys.argv[2]

parameters = {
    "db_password": "/ha-3tier-webapp/database/password",
    "app_secret_key": "/ha-3tier-webapp/app/secret-key",
    "admin_username": "/ha-3tier-webapp/app/admin-username",
    "admin_password_hash": "/ha-3tier-webapp/app/admin-password-hash",
}

values = {}
missing = []

for key, name in parameters.items():
    result = subprocess.run(
        ["aws", "ssm", "get-parameter", "--name", name,
         "--with-decryption", "--region", region, "--output", "json"],
        text=True, capture_output=True
    )

    if result.returncode:
        if "ParameterNotFound" in result.stderr:
            missing.append(name)
            continue
        raise SystemExit(f"ERROR: Cannot read {name}: {result.stderr.strip()}")

    values[key] = json.loads(result.stdout)["Parameter"]["Value"]

print(f"Found {len(values)} of 4 SSM parameters.")
for name in missing:
    print(f"Missing: {name}")

output.write_text(json.dumps(values) + "\n", encoding="utf-8")
PYTHON

echo
echo "========== CHOOSE SSM CREDENTIAL CLEANUP =========="
echo "1. PRESERVE all four credentials in AWS"
echo "2. DELETE all existing project credentials in AWS"
echo "3. Cancel cleanup"
read -r -p 'Choose [1/2/3]: ' SSM_CHOICE

case "$SSM_CHOICE" in
    1)
        EXISTING_COUNT="$(python3 - "$SECRET_VARS_FILE" <<'PYTHON'
import json, sys
print(len(json.load(open(sys.argv[1]))))
PYTHON
)"
        if [[ "$EXISTING_COUNT" != "4" ]]; then
            echo "ERROR: Cannot preserve an incomplete credential set."
            echo "Restore or complete the missing parameters before cleanup."
            exit 1
        fi
        PRESERVE_SSM=1
        echo "All four SSM credentials will be preserved."
        ;;
    2)
        PRESERVE_SSM=0
        echo "All existing project SSM credentials will be included in cleanup."
        ;;
    *)
        echo "Cleanup cancelled. No Terraform state or AWS resources changed."
        exit 0
        ;;
esac

echo
echo "========== RECONCILE SSM PARAMETERS WITH TERRAFORM STATE =========="

for entry in "${SSM_ENTRIES[@]}"; do
    address="${entry%%:*}"
    parameter="${entry#*:}"

    if aws ssm get-parameter --name "$parameter" --region "$AWS_REGION" \
        --query 'Parameter.Name' --output text >/dev/null 2>&1; then
        if ! terraform state list | grep -Fxq "$address"; then
            echo "Importing existing parameter into Terraform state: $parameter"
            terraform import -input=false \
                -var-file="$SECRET_VARS_FILE" "$address" "$parameter"
        fi
    fi
done

if [[ "$PRESERVE_SSM" == "1" ]]; then
    # Arm recovery before the first state change.
    RESTORE_SSM=1
    echo
    echo "========== TEMPORARILY DETACH SSM PARAMETERS =========="
    for entry in "${SSM_ENTRIES[@]}"; do
        address="${entry%%:*}"
        if terraform state list | grep -Fxq "$address"; then
            terraform state rm "$address"
            echo "Temporarily detached: $address"
        fi
    done
fi

PLAN_FILE="$TF_DIR/destroy-$(date +%Y%m%d-%H%M%S).tfplan"

echo
echo "========== GENERATE DESTROY PLAN =========="
terraform plan \
    -destroy \
    -input=false \
    -var-file="$SECRET_VARS_FILE" \
    -out="$PLAN_FILE" \
    "${SNAPSHOT_ARGS[@]}"

echo
echo "========== REVIEW DESTROY PLAN =========="
terraform show -no-color "$PLAN_FILE"

echo
echo "WARNING: This operation deletes AWS infrastructure."
if [[ "$PRESERVE_SSM" == "1" ]]; then
    echo "The four SSM credentials will remain in AWS."
else
    echo "Existing project SSM credentials are included in the destroy operation."
fi

if [[ -n "$SNAPSHOT_ID" ]]; then
    echo "Final RDS snapshot: $SNAPSHOT_ID (may incur storage charges)."
else
    echo "RDS database contents will be permanently deleted."
fi

echo
read -r -p 'Type DESTROY to apply this plan: ' APPROVAL

if [[ "$APPROVAL" != "DESTROY" ]]; then
    echo "Cleanup cancelled. Terraform will be restored to track preserved resources."
    exit 0
fi

echo
echo "========== CHECK DATABASE DELETION PROTECTION =========="
DB_PROTECTION="$(aws rds describe-db-instances \
    --db-instance-identifier "$DB_IDENTIFIER" \
    --query 'DBInstances[0].DeletionProtection' \
    --output text 2>/dev/null || true)"

if [[ "$DB_PROTECTION" == "True" ]]; then
    echo "Disabling RDS deletion protection after approval..."
    # Arm recovery before changing the RDS setting.
    RESTORE_DB_PROTECTION=1

    aws rds modify-db-instance \
        --db-instance-identifier "$DB_IDENTIFIER" \
        --no-deletion-protection \
        --apply-immediately

    aws rds wait db-instance-available \
        --db-instance-identifier "$DB_IDENTIFIER"
fi

echo
echo "========== APPLY APPROVED DESTROY PLAN =========="
terraform apply -input=false "$PLAN_FILE"
DESTROY_APPLIED=1
RESTORE_SSM=0
RESTORE_DB_PROTECTION=0

echo
echo "========== CLEANUP COMPLETE =========="
echo "Terraform destroy operation completed."
if [[ -n "$SNAPSHOT_ID" ]]; then
    echo "Final snapshot requested: $SNAPSHOT_ID"
fi

echo
echo "========== CHECK REMAINING PROJECT RESOURCES =========="
echo "--- Project VPCs ---"
aws ec2 describe-vpcs \
    --filters "Name=tag:Project,Values=Highly-Available-3-Tier-WebApp" \
    --query 'Vpcs[].VpcId' --output table

echo "--- Project Load Balancers ---"
aws elbv2 describe-load-balancers \
    --query "LoadBalancers[?LoadBalancerName=='ha-3tier-webapp-alb'].LoadBalancerName" \
    --output table

echo "--- Project Auto Scaling Groups ---"
aws autoscaling describe-auto-scaling-groups \
    --query "AutoScalingGroups[?AutoScalingGroupName=='ha-3tier-webapp-asg'].AutoScalingGroupName" \
    --output table

echo "--- Project RDS Instances ---"
aws rds describe-db-instances \
    --query "DBInstances[?DBInstanceIdentifier=='$DB_IDENTIFIER'].DBInstanceIdentifier" \
    --output table

echo
echo "Check AWS Billing for remaining charges."
