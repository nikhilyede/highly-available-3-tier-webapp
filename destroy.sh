#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$PROJECT_DIR/terraform"
EXPECTED_ACCOUNT_ID="${EXPECTED_AWS_ACCOUNT_ID:-}"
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

PLAN_FILE="$TF_DIR/destroy-$(date +%Y%m%d-%H%M%S).tfplan"

echo
echo "========== GENERATING DESTROY PLAN =========="

terraform init -input=false
terraform validate

terraform plan \
    -destroy \
    -input=false \
    -out="$PLAN_FILE" \
    "${SNAPSHOT_ARGS[@]}"

echo
echo "========== DESTROY PLAN REVIEW =========="
terraform show -no-color "$PLAN_FILE"

echo
echo "WARNING: This operation deletes AWS infrastructure."
if [[ -n "$SNAPSHOT_ID" ]]; then
    echo "The final RDS snapshot will remain and may incur storage charges."
else
    echo "The RDS database and its data will be permanently deleted."
fi

echo
read -r -p 'Type DESTROY to approve infrastructure cleanup: ' APPROVAL

if [[ "$APPROVAL" != "DESTROY" ]]; then
    echo "Cleanup cancelled. No resources were destroyed."
    echo "Temporary destroy plan will be removed."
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
