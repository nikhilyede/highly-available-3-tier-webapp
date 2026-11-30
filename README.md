# Highly Available 3-Tier AWS Web Application

An AWS-hosted web application demonstrating a highly available three-tier architecture using Terraform, Python Flask, Amazon EC2, Application Load Balancer, Auto Scaling, Amazon RDS MySQL, Amazon S3, Systems Manager and CloudWatch.

**Operating model: On-demand deployment.**

This project is not intended to run continuously. AWS infrastructure is created when a demonstration is required and destroyed afterwards to reduce ongoing costs.


## Repository Setup

Clone the project from GitHub:

```bash
git clone https://github.com/nikhilyede/highly-available-3-tier-webapp.git
cd highly-available-3-tier-webapp
```

## Quick Start & Documentation

| Action | Guide |
|---|---|
| Deploy AWS infrastructure | [Deployment Guide](docs/DEPLOYMENT.md) |
| Destroy AWS infrastructure | [Destroy Instructions](#8-destroy-the-infrastructure) |
| Manage on-demand operations | [Operations Guide](docs/ON-DEMAND-OPERATIONS.md) |
| Understand the AWS architecture | [Architecture Guide](docs/ARCHITECTURE.md) |

**Important:** This project uses on-demand AWS infrastructure. Deploy only when needed and destroy resources after demonstrations to reduce ongoing costs.

---

## 1. Project Overview

The project demonstrates how to build and operate a web application using a separated three-tier architecture.

| Tier | AWS component | Responsibility |
|---|---|---|
| Presentation | Application Load Balancer | Receives public HTTP requests and distributes traffic |
| Application | EC2 Auto Scaling Group | Runs the Python Flask application in private subnets |
| Database | Amazon RDS MySQL | Stores application and task data in private subnets |

The infrastructure is deployed across two Availability Zones in AWS Region `us-east-1`.

Terraform provisions the AWS resources, while the application provides a CloudOps monitoring dashboard and a database-backed Task Manager.

## 2. Architecture

```mermaid
flowchart TB
    USER[Internet Users]
    ALB[Application Load Balancer]

    subgraph AWS[AWS Cloud - us-east-1]
        subgraph VPC[VPC - 10.0.0.0/16]
            subgraph PUBLIC[Public Subnets - Two AZs]
                ALB
                NAT1[NAT Gateway 1]
                NAT2[NAT Gateway 2]
            end

            subgraph APP[Private Application Subnets]
                EC2A[EC2 Instance - AZ 1]
                EC2B[EC2 Instance - AZ 2]
            end

            subgraph DB[Private Database Subnets]
                RDS[(Amazon RDS MySQL)]
            end
        end

        S3[Amazon S3 - Application Package]
        SSM[Systems Manager Parameter Store]
        CW[Amazon CloudWatch]
    end

    USER --> ALB
    ALB --> EC2A
    ALB --> EC2B
    EC2A --> RDS
    EC2B --> RDS
    EC2A --> S3
    EC2B --> S3
    EC2A --> SSM
    EC2B --> SSM
    EC2A --> CW
    EC2B --> CW
    EC2A --> NAT1
    EC2B --> NAT2
```

### How a request travels

1. A visitor opens the application URL.
2. The Application Load Balancer receives the request.
3. The load balancer forwards the request to a healthy application instance.
4. Flask processes the request.
5. If database information is required, Flask communicates with RDS MySQL.
6. The response travels back through the load balancer to the visitor.

The database is not publicly accessible. Application instances are in private subnets and receive traffic through the load balancer.

**Availability note:** Application instances are configured across two Availability Zones. RDS is currently Single-AZ, so this is not a fully Multi-AZ database architecture.

## 3. Main Features

### CloudOps Dashboard

- AWS infrastructure overview.
- EC2 instance information and CPU monitoring.
- Auto Scaling Group information.
- Load balancer and target health information.
- RDS database status and configuration.
- CloudWatch alarm information.
- SNS topic and subscription overview where available.
- Region-based monitoring where supported by the application.

### Task Manager

- Create and manage tasks.
- Update task information and status.
- Store task records in MySQL.
- Retain task data independently of EC2 instance replacement.

### Infrastructure and Security

- Infrastructure managed through reusable Terraform modules.
- Public, private application and private database subnets.
- Security groups separating the three tiers.
- Database credentials stored in Systems Manager Parameter Store.
- Private S3 application artifact bucket.
- EC2 IAM role for application access to AWS services.
- IMDSv2 required for EC2 instances.

## 4. Technology Stack

| Category | Technology |
|---|---|
| Cloud platform | Amazon Web Services |
| Infrastructure as Code | Terraform |
| Application | Python, Flask |
| Database | Amazon RDS, MySQL 8.0 |
| Compute | Amazon EC2 |
| Scaling | EC2 Auto Scaling |
| Load balancing | Application Load Balancer |
| Monitoring | Amazon CloudWatch |
| Secret storage | AWS Systems Manager Parameter Store |
| Application package | Amazon S3 |
| Operating environment | Linux |
| Version control | Git, GitHub |

## 5. Screenshots

Screenshots demonstrate the application and AWS monitoring interface without requiring a live AWS deployment.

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

## 6. Repository Structure

```text
.
├── application/
│   ├── app.py
│   ├── aws_monitoring.py
│   ├── infrastructure_monitoring.py
│   ├── init_db.py
│   ├── requirements.txt
│   ├── static/
│   └── templates/
├── terraform/
│   ├── main.tf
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
│   ├── DATA-RECOVERY.md
│   └── ON-DEMAND-OPERATIONS.md
├── screenshots/
├── deploy.sh
├── destroy.sh
├── README.md
└── LICENSE
```

## 7. Deploy the Project

### Prerequisites

- An AWS account.
- AWS CLI installed and configured.
- Terraform installed.
- Python 3 installed.
- IAM permissions to create and manage the required AWS resources.
- A Linux environment such as Ubuntu or WSL.

Verify your AWS identity:

```bash
aws sts get-caller-identity
aws configure get region
terraform version
python3 --version
```

The deployment script verifies your AWS identity and supports an optional expected-account check using EXPECTED_AWS_ACCOUNT_ID.

### Administrator Login – First-Time Setup

During the first deployment, if the required credentials do not already exist in AWS Systems Manager Parameter Store (SSM), `deploy.sh` asks you to create them:

1. Enter your administrator username.
2. Enter a password of at least 12 characters (input is hidden).
3. Confirm your password.

The script securely hashes your administrator password and automatically generates the database password and Flask session secret.

**Subsequent deployments:** If all four required SSM parameters exist, the script automatically reuses them. It does not ask you to create new administrator credentials.

If only some required parameters exist, deployment stops and reports the missing parameters rather than silently replacing credentials.

The `destroy.sh` script preserves these credentials in SSM so they can be reused when you deploy again.

Keep your administrator username and password safe. The original password cannot be retrieved from SSM because only its hash is stored.

After deployment, open your application URL followed by `/login` and sign in with your existing administrator credentials.

### Start deployment

```bash
./deploy.sh
```

The script:

1. Checks required tools and files.
2. Verifies AWS identity and the optional expected-account guard.
3. Packages the Flask application.
4. Initializes Terraform.
5. Validates the infrastructure configuration.
6. Generates and displays the Terraform deployment plan.
7. Requests explicit approval.

Review the plan carefully. Type `DEPLOY` only when you are ready to create the AWS infrastructure.

### Open the application

After successful deployment:

```bash
cd terraform
terraform output -raw application_url
```

Open the displayed URL in your browser.

The current load balancer configuration uses HTTP. Do not use real or reused passwords through an HTTP login. HTTPS must be configured before using the application as a production service.

More details: [Deployment Guide](docs/DEPLOYMENT.md).

## 8. Destroy the Infrastructure

**Important: Destroy the infrastructure after the demonstration.**

Return to the project root:

```bash
cd ~/highly-available-3-tier-webapp
./destroy.sh
```

The cleanup script:

1. Verifies AWS identity and the optional expected-account guard.
2. Checks Terraform state.
3. Generates a Terraform destroy plan.
4. Displays the resources that will be deleted.
5. Requests explicit confirmation.
6. Applies the approved destroy plan.
7. Checks for remaining project infrastructure.

Type `DESTROY` only after reviewing the plan.

### Optional: Preserve the database

If you need to retain database contents, use:

```bash
./destroy.sh --snapshot
```

This requests a final RDS snapshot before deleting the database. A retained snapshot can continue to incur storage charges. Delete it later if it is no longer needed.

Without `--snapshot`, the database and its contents are permanently deleted.

**Never delete the Terraform state file before running the destroy process.** Terraform needs the state to identify and remove the resources it created.

See [On-Demand Operations](docs/ON-DEMAND-OPERATIONS.md).

## 9. Cost Management

This architecture is designed to demonstrate high availability, not to run continuously for a learning project.

Resources that can generate charges include:

- NAT Gateways and their data processing.
- Application Load Balancer.
- EC2 instances.
- RDS MySQL.
- Elastic IP addresses.
- Data transfer.
- CloudWatch usage.
- Retained database snapshots.

Stopping EC2 instances does not remove all these charges.

Recommended operating procedure:

1. Keep the source code and screenshots in GitHub.
2. Deploy only when a live demonstration is needed.
3. Verify the dashboard and application.
4. Capture any additional screenshots.
5. Run the destroy script.
6. Check the AWS Billing console and confirm that no unwanted resources remain.

AWS billing information may take time to reflect newly created or deleted resources.

## 10. Security Notes

- Never commit `.env` files, Terraform variable files, state files, plans, passwords or private keys.
- Use Parameter Store for application secrets.
- Keep RDS in private subnets.
- Restrict database access to the application security group.
- Review IAM permissions before deployment.
- The current ALB listener uses HTTP, not HTTPS.
- Configure TLS and secure cookies before using public authentication with real credentials.

## 11. Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Deployment](docs/DEPLOYMENT.md)
- [Data Recovery](docs/DATA-RECOVERY.md)
- [On-Demand Operations and Cleanup](docs/ON-DEMAND-OPERATIONS.md)

## 12. Project Status

This repository documents an on-demand AWS deployment.

The GitHub repository provides the source code, Terraform infrastructure, deployment and cleanup automation, screenshots and operational documentation. The AWS environment is not intended to remain running continuously.

A live URL may be unavailable when the infrastructure has been destroyed.

## License

See [LICENSE](LICENSE).
