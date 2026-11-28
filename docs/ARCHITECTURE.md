# AWS Architecture

## 1. Overview

The project uses a three-tier architecture on AWS. An Application Load Balancer accepts public HTTP traffic and forwards requests to Flask application instances in private subnets. The application communicates with an RDS MySQL database in private database subnets.

Terraform defines the infrastructure through reusable modules.

## 2. Request Flow

1. A user sends an HTTP request to the Application Load Balancer.
2. The ALB listener forwards traffic to its application target group.
3. The target group routes traffic to healthy EC2 application instances.
4. The Flask application processes dashboard or Task Manager requests.
5. Task Manager data is read from or written to RDS MySQL.
6. The application uses AWS services for monitoring, artifact access, and parameter retrieval as configured.

The application health endpoint is `/health`.

## 3. AWS Components

| Component | Purpose |
|---|---|
| Amazon VPC | Isolated project network |
| Public subnets | ALB and internet-facing network entry |
| Private application subnets | EC2 application instances |
| Private database subnets | RDS database networking |
| Internet Gateway | Internet connectivity for public subnets |
| NAT Gateways | Outbound connectivity for private subnets |
| Application Load Balancer | HTTP traffic distribution |
| EC2 Auto Scaling Group | Application instance management |
| Amazon RDS MySQL 8.0 | Persistent application data |
| Amazon S3 | Application release artifact storage |
| Systems Manager Parameter Store | Database credential retrieval |
| Amazon CloudWatch | Monitoring and alarm information |

The network design uses two public, two private application, and two private database subnets across two Availability Zones.

## 4. Network Design

- The VPC contains public, application-private, and database-private subnet tiers.
- The ALB is deployed in public subnets.
- EC2 instances are deployed in private application subnets.
- RDS is deployed in private database subnets.
- The database is not intended to be publicly accessible.
- NAT Gateways provide outbound connectivity for private resources.
- The Internet Gateway provides internet connectivity to public subnets.

## 5. Security Design

The intended traffic boundaries are:

| Traffic | Intended access |
|---|---|
| Internet to ALB | HTTP on port 80 |
| ALB to application | Application port 5000 |
| Application to RDS | MySQL port 3306 |
| Application to AWS services | Through the configured IAM role and AWS service endpoints or outbound network path |

The application security group should allow application traffic from the ALB security group. The database security group should allow MySQL traffic from the application security group, not arbitrary public sources.

The EC2 instance profile supplies AWS permissions required by the application. Database credentials are retrieved using Systems Manager Parameter Store.

## 6. Application Availability

The Auto Scaling Group is configured as follows:

| Setting | Value |
|---|---:|
| Minimum capacity | 2 |
| Desired capacity | 2 |
| Maximum capacity | 4 |
| Health check type | ELB |
| Health check grace period | 600 seconds |

Application instances are distributed across two Availability Zones. The ALB target group checks application health and routes requests to healthy targets.

**Database limitation:** The RDS resource explicitly sets `multi_az = false`. The database is Single-AZ, so database failover across Availability Zones is not provided by the current configuration.

## 7. Monitoring

The root Terraform configuration declares the `High CPU Usage` CloudWatch metric alarm.

The configured alarm uses:

- Namespace: `AWS/EC2`
- Metric: `CPUUtilization`
- Statistic: `Average`
- Period: 300 seconds
- Threshold: 80%
- Evaluation periods: 1
- Comparison: Greater than threshold

The alarm uses the configured Auto Scaling Group dimension and supports an SNS alarm action when an SNS topic ARN is provided.

The dashboard also retrieves AWS monitoring and infrastructure information through its application API.

## 8. Terraform Modules

| Module | Responsibility |
|---|---|
| `vpc` | VPC, subnets, routing and network resources |
| `security` | Security groups and network access rules |
| `alb` | Load balancer, target group and listener |
| `compute` | EC2 launch configuration and Auto Scaling |
| `database` | RDS MySQL instance and database settings |

Root Terraform files configure the AWS provider, variables, module composition, alarm, and outputs.

## 9. Architecture Diagram

```mermaid
flowchart TB
    USER[Users] --> ALB[Public Application Load Balancer]

    subgraph VPC[AWS VPC]
        subgraph PUBLIC[Public Subnets - Two AZs]
            ALB
            NAT[NAT Gateways]
        end

        subgraph PRIVATE_APP[Private Application Subnets - Two AZs]
            ASG[EC2 Auto Scaling Group]
            APP1[Application Instance - AZ 1]
            APP2[Application Instance - AZ 2]
            ASG --> APP1
            ASG --> APP2
        end

        subgraph PRIVATE_DB[Private Database Subnets]
            RDS[(RDS MySQL - Single-AZ)]
        end

        ALB --> ASG
        APP1 --> RDS
        APP2 --> RDS
        APP1 --> NAT
        APP2 --> NAT
    end

    APP1 --> S3[Amazon S3]
    APP1 --> SSM[Systems Manager]
    APP1 --> CW[CloudWatch]
```

This diagram describes the logical architecture. It does not imply Multi-AZ RDS or automatic database failover.
