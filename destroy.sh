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

cleanup() {
    if [[ -n "$PLAN_FILE" && -f "$PLAN_FILE" ]]; then
        rm -f -- "$PLAN_FILE"
    fi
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
echo "========== VERIFYING AWS ACCOUNT =========="

ACTUAL_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

aws sts get-caller-identity --output table

if [[ -n "$EXPECTED_ACCOUNT_ID" && "$ACTUAL_ACCOUNT_ID" != "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "ERROR: AWS account mismatch."
    echo "Expected: $EXPECTED_ACCOUNT_ID"
    echo "Actual:   $ACTUAL_ACCOUNT_ID"
    exit 1
fi

if [[ -z "$EXPECTED_ACCOUNT_ID" ]]; then
    echo "No optional account guard configured."
    echo "Verify the displayed AWS account before approving destruction."
fi

if ! terraform state list >/dev/null 2>&1; then
    echo "ERROR: Terraform state is unavailable."
    echo "Do not delete or recreate the state file."
    exit 1
fi

if [[ -z "$(terraform state list)" ]]; then
    echo "No Terraform-managed resources found in state."
    exit 0
fi

echo
echo "========== DATABASE SNAPSHOT OPTION =========="
echo "Default: Destroy the database without retaining a final snapshot."
echo "Optional: Use --snapshot to retain a final RDS snapshot."
echo

SNAPSHOT_ARGS=()
SNAPSHOT_ID=""

if [[ "${1:-}" == "--snapshot" ]]; then
    SNAPSHOT_ID="ha-3tier-webapp-final-$(date +%Y%m%d-%H%M%S)"
    SNAPSHOT_ARGS=(-var="final_snapshot_identifier=$SNAPSHOT_ID")
    echo "A final database snapshot will be retained:"
    echo "$SNAPSHOT_ID"
elif [[ -n "${1:-}" ]]; then
    echo "Usage: ./destroy.sh [--snapshot]"
    exit 1
else
    echo "No final snapshot will be retained."
    echo "Database contents will be permanently deleted."
fi

# Terraform requires the variable even during destroy.
# This temporary value is not used to update the database.
export TF_VAR_db_password="${TF_VAR_db_password:-$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')}"

echo
echo "========== TERRAFORM INIT AND VALIDATION =========="

terraform init -input=false
terraform validate

echo
echo "========== VERIFY SSM PARAMETERS TO PRESERVE =========="

SSM_ENTRIES=(
    "aws_ssm_parameter.db_password:/ha-3tier-webapp/database/password"
    "aws_ssm_parameter.app_secret_key:/ha-3tier-webapp/app/secret-key"
    "aws_ssm_parameter.admin_username:/ha-3tier-webapp/app/admin-username"
    "aws_ssm_parameter.admin_password_hash:/ha-3tier-webapp/app/admin-password-hash"
)

for entry in "${SSM_ENTRIES[@]}"; do
    parameter="${entry#*:}"
    if ! aws ssm get-parameter --name "$parameter" --region "$AWS_REGION" \
        --query 'Parameter.Name' --output text >/dev/null 2>&1; then
        echo "ERROR: Required SSM parameter is missing or inaccessible:"
        echo "  $parameter"
        echo "No Terraform state changes or destruction performed."
        exit 1
    fi
    echo "Verified: $parameter"
done

echo
echo "The four SSM credentials will be preserved in AWS."
echo "The infrastructure destroy plan will be generated after"
echo "detaching these parameters from Terraform state."
echo
read -r -p 'Type PRESERVE to continue to destroy-plan review: ' FIRST_APPROVAL

if [[ "$FIRST_APPROVAL" != "PRESERVE" ]]; then
    echo "Cancelled. No state changes or destruction performed."
    exit 0
fi

echo
echo "========== PRESERVE SSM PARAMETERS =========="

for entry in "${SSM_ENTRIES[@]}"; do
    address="${entry%%:*}"
    if terraform state list | grep -Fxq "$address"; then
        terraform state rm "$address"
        echo "Detached from Terraform state: $address"
    else
        echo "Not currently tracked (will remain in AWS): $address"
    fi
done

PLAN_FILE="$TF_DIR/destroy-$(date +%Y%m%d-%H%M%S).tfplan"

echo
echo "========== GENERATING FINAL DESTROY PLAN =========="

terraform plan \
    -destroy \
    -input=false \
    -out="$PLAN_FILE" \
    "${SNAPSHOT_ARGS[@]}"

echo
echo "========== FINAL DESTROY PLAN REVIEW =========="
terraform show -no-color "$PLAN_FILE"

echo
echo "WARNING: This operation deletes AWS infrastructure."
echo "The four SSM credential parameters are excluded and will remain in AWS."
if [[ -n "$SNAPSHOT_ID" ]]; then
    echo "The final RDS snapshot will be retained and may incur storage charges."
else
    echo "The RDS database and its data will be permanently deleted."
fi

echo
read -r -p 'Type DESTROY to apply this final plan: ' APPROVAL

if [[ "$APPROVAL" != "DESTROY" ]]; then
    echo "Destruction cancelled. AWS infrastructure was not destroyed."
    echo "The SSM parameters remain in AWS but are now detached from Terraform state."
    echo "The next deployment will import them automatically."
    exit 0
fi

echo
echo "========== CHECKING DATABASE DELETION PROTECTION =========="

DB_PROTECTION="$(aws rds describe-db-instances \
    --db-instance-identifier "$DB_IDENTIFIER" \
    --query 'DBInstances[0].DeletionProtection' \
    --output text 2>/dev/null || true)"

if [[ "$DB_PROTECTION" == "True" ]]; then
    echo "Disabling RDS deletion protection after approval..."
    aws rds modify-db-instance \
        --db-instance-identifier "$DB_IDENTIFIER" \
        --no-deletion-protection \
        --apply-immediately

    aws rds wait db-instance-available \
        --db-instance-identifier "$DB_IDENTIFIER"
fi

echo
echo "========== APPLYING APPROVED DESTROY PLAN =========="

terraform apply -input=false "$PLAN_FILE"

echo
echo "========== CLEANUP COMPLETE =========="
echo "Terraform destroy operation completed."

if [[ -n "$SNAPSHOT_ID" ]]; then
    echo "Final snapshot requested: $SNAPSHOT_ID"
fi

echo
echo "========== CHECKING FOR REMAINING PROJECT RESOURCES =========="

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
echo "Check the AWS Billing console for any remaining charges."
echo "Remember: retained RDS snapshots and other separately retained"
echo "resources can continue to incur charges."
