# Data Preservation and Recovery Runbook

## 1. Objective

Preserve Task Manager records while removing running AWS infrastructure to reduce ongoing costs, then rebuild the environment and restore those records from an RDS snapshot.

**Current status: Pending.** Terraform supports optional snapshot restoration and final snapshot creation. A complete teardown-and-restore cycle has not yet been executed or verified.

## 2. What Must Be Preserved

Before removing AWS infrastructure, preserve:

1. A final RDS snapshot containing the Task Manager records.
2. Terraform source code and the provider lock file.
3. Terraform state and a secure state backup.
4. The original RDS master password and database username.
5. Application source code and the deployment package generation process.
6. AWS region and snapshot identifier.
7. Required details about manually created AWS resources, including the CloudWatch alarm.
8. Any required S3 release artifacts.

Terraform state may contain sensitive information. Encrypt backups and restrict access. Do not store credentials in Git or in an unprotected backup.

## 3. Pre-Teardown Checklist

- [ ] Confirm the dashboard is working.
- [ ] Confirm Task Manager records can be read and updated.
- [ ] Record a task count and at least one known test record.
- [ ] Capture dashboard and Task Manager screenshots.
- [ ] Record the live ALB URL and AWS region.
- [ ] Back up Terraform state securely.
- [ ] Preserve the database username and master password securely.
- [ ] Identify resources not tracked by Terraform.
- [ ] Identify required S3 release artifacts.
- [ ] Confirm a unique final snapshot identifier.
- [ ] Review expected AWS charges and retained resources.

Do not proceed if the records cannot be read or the database backup strategy is uncertain.

## 4. Final RDS Snapshot

Choose a unique RDS snapshot identifier.

Example:

`ha-3tier-webapp-final-2026-11-28`

The Terraform database module supports an optional `final_snapshot_identifier`.

When an identifier is supplied:

- `skip_final_snapshot` is set to `false`.
- RDS is instructed to create a final snapshot during deletion.
- The snapshot remains independently of the deleted DB instance.

Do not proceed until AWS reports the final snapshot status as `available`.

Record:

- Snapshot identifier and ARN.
- Creation time.
- Database engine and version.
- Encryption status.
- AWS region.
- The task count and known records present before teardown.

If snapshot creation fails, stop the teardown.

## 5. Teardown Precautions

Teardown is destructive and requires explicit authorization.

Before proceeding:

- Review every resource in the Terraform destroy plan.
- Confirm the final snapshot identifier.
- Preserve Terraform state and source code.
- Check S3 for manually uploaded release objects.
- Identify resources outside Terraform state.
- Account for the existing CloudWatch alarm.
- Check for billable resources such as NAT Gateways, load balancers, storage, and snapshots.
- Confirm the retained database snapshot will not be deleted.

Do not delete the retained RDS snapshot. Be aware that retaining snapshots and S3 artifacts can continue to incur AWS charges.

## 6. Rebuild and Restore

The planned restoration sequence is:

1. Restore the project source and Terraform configuration.
2. Confirm the correct AWS account and region.
3. Restore the correct Terraform state or prepare a carefully reviewed new state.
4. Rebuild `application.zip`.
5. Set `db_snapshot_identifier` to the verified final snapshot identifier.
6. Set `final_snapshot_identifier` to `null` during normal operation.
7. Supply the original database master password securely where required by the configuration.
8. Ensure the application's Systems Manager SecureString password matches the restored database credentials.
9. Run Terraform initialization, formatting checks, and validation.
10. Generate and review a Terraform plan.
11. Import the existing CloudWatch alarm only if it is not already tracked in the active state.
12. Deploy only after reviewing and authorizing the plan.

The expected RDS instance identifier is:

`ha-3tier-webapp-mysql`

The previous instance must be removed before another instance can be created with the same identifier. Confirm the actual AWS resource state before attempting a rebuild.

When restoring from a snapshot, the database name, username, and password are inherited from that snapshot. Do not assume that changing a new database password variable will change the restored database credentials.

## 7. Verify Restored Data

After the application and database are running:

- [ ] Confirm RDS status is `available`.
- [ ] Confirm the application connects to RDS.
- [ ] Confirm the ALB target group has healthy targets.
- [ ] Confirm `/health` returns a healthy response.
- [ ] Confirm the dashboard loads.
- [ ] Confirm the Task Manager loads.
- [ ] Compare the restored task count with the pre-teardown record.
- [ ] Verify known task records and their statuses.
- [ ] Create and update a test task.
- [ ] Confirm the test changes persist after reloading the application.
- [ ] Confirm the CloudWatch alarm is present and correctly managed.
- [ ] Confirm monitoring APIs return expected information.

Do not mark recovery successful merely because the database reports `available`. The records and application workflows must also be checked.

## 8. Recovery Test Record

**Status: Pending — end-to-end recovery not yet verified.**

Complete this record after a real restore test:

| Verification item | Result |
|---|---|
| Snapshot identifier | Pending |
| Snapshot status | Pending |
| Restore date | Pending |
| Restored RDS status | Pending |
| Task count before teardown | Pending |
| Task count after restoration | Pending |
| Known records verified | Pending |
| Task creation and update test | Pending |
| Application verification | Pending |

Only change the recovery status to **Verified** after the restored records and application functionality have been checked successfully.
