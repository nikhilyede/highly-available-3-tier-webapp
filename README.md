# Highly Available 3-Tier AWS Web Application

A cloud-hosted web application built with AWS, Terraform, Python Flask, MySQL, and monitoring integrations. The project demonstrates infrastructure provisioning, application deployment, load balancing, Auto Scaling, database persistence, and operational visibility.

**Live demo:** [Open CloudOps Dashboard](http://ha-3tier-webapp-alb-404270988.us-east-1.elb.amazonaws.com)

> The demo uses HTTP, not HTTPS. Its availability depends on the AWS environment remaining deployed. It may be unavailable during cost-saving shutdowns.

## Project Overview

This project implements a three-tier AWS architecture:

1. **Presentation and entry tier:** An internet-facing Application Load Balancer.
2. **Application tier:** Flask application instances in private subnets, managed by an EC2 Auto Scaling Group across two Availability Zones.
3. **Database tier:** Amazon RDS for MySQL in private database subnets.

Terraform manages the infrastructure. The application provides a CloudOps dashboard and a Task Manager backed by MySQL.

## Key Features

- Application Load Balancer distributes incoming HTTP traffic.
- EC2 Auto Scaling Group configured with minimum 2, desired 2, and maximum 4 instances.
- Application instances deployed across two Availability Zones.
- RDS MySQL database in private database subnets.
- Task Manager records persisted in MySQL.
- AWS monitoring and infrastructure information displayed in the dashboard.
- CloudWatch CPU alarm with an 80% threshold.
- Systems Manager Parameter Store integration for database credentials.
- Terraform modules for infrastructure components.
- Documented database snapshot preservation and recovery workflow.

## Architecture

```mermaid
flowchart TB
    U[Users] --> ALB[Application Load Balancer]

    subgraph VPC[AWS VPC]
        subgraph APP[Private Application Subnets]
            ASG[EC2 Auto Scaling Group]
            AZ1[Availability Zone 1]
            AZ2[Availability Zone 2]
            ASG --> AZ1
            ASG --> AZ2
        end

        subgraph DB[Private Database Subnets]
            RDS[(RDS MySQL - Single-AZ)]
        end

        ALB --> ASG
        ASG --> RDS
    end

    ASG --> CW[CloudWatch]
    ASG --> SSM[Systems Manager Parameter Store]
    ASG --> S3[Amazon S3]
```

**Availability limitation:** The application instances are distributed across two Availability Zones. The RDS database is configured as Single-AZ (`multi_az = false`). This project therefore does not provide Multi-AZ database failover.

## Technology Stack

| Area | Technologies |
|---|---|
| Cloud | AWS |
| Infrastructure as Code | Terraform |
| Application | Python, Flask |
| Database | Amazon RDS, MySQL 8.0 |
| Compute | Amazon EC2, Auto Scaling |
| Load balancing | Application Load Balancer |
| Monitoring | Amazon CloudWatch |
| Credentials | AWS Systems Manager Parameter Store |
| Artifact storage | Amazon S3 |
| Operating environment | Linux |
| Source control | Git, GitHub |

## Application Components

### CloudOps Dashboard

- AWS infrastructure overview.
- CloudWatch alarm status.
- Compute, database, and service information.
- Infrastructure activity information.
- Multi-region monitoring overview where supported by the application.

### Task Manager

- Create and manage tasks.
- Update task information and status.
- Store records in MySQL.
- Retain task records in the database independently of application instance replacement.

## Application Screenshots

### CloudOps Dashboard

![CloudOps Dashboard](screenshots/01-dashboard-overview.png)

### CloudWatch Monitoring

![CloudWatch Monitoring](screenshots/02-cloudwatch-monitoring.png)

### AWS Infrastructure and Database

![AWS Infrastructure and Database](screenshots/03-aws-infrastructure-database.png)

### Infrastructure Activity Log

![Infrastructure Activity Log](screenshots/04-infrastructure-activity-log.png)

### Task Manager

![Task Manager](screenshots/05-task-manager-overview.png)

### Task Management Workflow

![Task Management Workflow](screenshots/06-task-manager-workflow.png)

## Repository Structure

```text
.
├── application/
│   ├── app.py
│   ├── aws_monitoring.py
│   ├── infrastructure_monitoring.py
│   ├── init_db.py
│   ├── requirements.txt
│   ├── static/
│   │   ├── css/
│   │   └── js/
│   └── templates/
├── terraform/
│   ├── main.tf
│   ├── provider.tf
│   ├── variables.tf
│   ├── outputs.tf
│   └── modules/
│       ├── alb/
│       ├── compute/
│       ├── database/
│       ├── security/
│       └── vpc/
├── docs/
│   ├── ARCHITECTURE.md
│   ├── DEPLOYMENT.md
│   └── DATA-RECOVERY.md
├── screenshots/
├── .gitignore
├── LICENSE
└── README.md
```

## Documentation

- [AWS Architecture](docs/ARCHITECTURE.md)
- [Deployment Guide](docs/DEPLOYMENT.md)
- [Data Preservation and Recovery Runbook](docs/DATA-RECOVERY.md)

## Deployment

The infrastructure is defined in the `terraform/` directory. The application package is generated from `application/` and uploaded to Amazon S3 for deployment.

See the [Deployment Guide](docs/DEPLOYMENT.md) for prerequisites, packaging, Terraform validation, planning, and verification.

Do not apply Terraform changes to an existing environment without checking the AWS account, region, state, and complete plan.

## Data Preservation

Task Manager records are stored in RDS MySQL. The recovery runbook describes how to preserve the database with an RDS snapshot and restore it during a future rebuild.

A complete teardown-and-restore test has not yet been verified. See [Data Recovery](docs/DATA-RECOVERY.md).

## Security and Operational Notes

- Do not commit `.env`, Terraform variable files, Terraform state, plan files, private keys, or credentials.
- Use secure storage for database passwords and state backups.
- Review IAM permissions and security group rules before deployment.
- The application uses an HTTP listener; HTTPS is not currently configured.
- Review AWS costs, especially NAT Gateways, load balancers, EC2, RDS, and snapshots.

## Current Project Status

- AWS application deployed and previously verified.
- Dashboard and Task Manager operational.
- Two EC2 instances managed by the Auto Scaling Group at the observed configuration.
- CloudWatch monitoring integrated.
- Terraform configuration and modules present.
- Snapshot restoration and final snapshot configuration implemented.
- Full database recovery testing remains pending.
- GitHub publication is in progress.

## License

See [LICENSE](LICENSE).
