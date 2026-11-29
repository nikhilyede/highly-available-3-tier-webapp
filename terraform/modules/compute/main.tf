data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# EC2 instance role
resource "aws_iam_role" "application" {
  name = "${var.project_name}-application-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = var.common_tags
}

resource "aws_iam_instance_profile" "application" {
  name = "${var.project_name}-application-profile"
  role = aws_iam_role.application.name
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.application.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "application" {
  name = "${var.project_name}-application-access"
  role = aws_iam_role.application.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "arn:aws:s3:::${var.artifact_bucket_name}/${var.artifact_object_key}"
      },
      {
        Effect = "Allow"
        Action = [
          "s3:ListBucket",
          "s3:GetBucketLocation"
        ]
        Resource = "arn:aws:s3:::${var.artifact_bucket_name}"
      },
      {
        Effect = "Allow"
        Action = ["ssm:GetParameter"]
        Resource = [
          "arn:aws:ssm:${var.aws_region}:*:parameter${var.db_password_parameter_name}",
          "arn:aws:ssm:${var.aws_region}:*:parameter/${var.project_name}/app/secret-key",
          "arn:aws:ssm:${var.aws_region}:*:parameter/${var.project_name}/app/admin-username",
          "arn:aws:ssm:${var.aws_region}:*:parameter/${var.project_name}/app/admin-password-hash"
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances",
          "ec2:DescribeRegions",
          "ec2:DescribeVpcs",
          "ec2:DescribeSubnets",
          "ec2:DescribeInternetGateways",
          "ec2:DescribeNatGateways",
          "autoscaling:DescribeAutoScalingGroups",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:DescribeAlarms",
          "elasticloadbalancing:DescribeLoadBalancers",
          "elasticloadbalancing:DescribeTargetGroups",
          "elasticloadbalancing:DescribeTargetHealth",
          "rds:DescribeDBInstances",
          "sns:ListTopics",
          "sns:ListSubscriptionsByTopic"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_launch_template" "application" {
  name_prefix   = "${var.project_name}-"
  image_id      = data.aws_ami.amazon_linux.id
  instance_type = var.instance_type

  vpc_security_group_ids = [
    var.application_security_group_id
  ]

  iam_instance_profile {
    name = aws_iam_instance_profile.application.name
  }

  user_data = base64encode(<<-USERDATA
    #!/bin/bash
    set -euo pipefail
    set +x
    exec > >(tee /var/log/cloudapp-bootstrap.log | logger -t cloudapp-bootstrap -s 2>/dev/console) 2>&1

    dnf install -y python3.11 python3.11-pip unzip awscli-2

    mkdir -p /opt/cloudapp
    cd /opt/cloudapp

    aws s3 cp "s3://${var.artifact_bucket_name}/${var.artifact_object_key}" application.zip --region ${var.aws_region}
    unzip -o application.zip
    python3.11 -m venv venv
    venv/bin/pip install --upgrade pip
    venv/bin/pip install -r requirements.txt

    export DB_PASSWORD="$(aws ssm get-parameter --name "${var.db_password_parameter_name}" --with-decryption --query Parameter.Value --output text --region ${var.aws_region})"
    export SECRET_KEY="$(aws ssm get-parameter --name "/${var.project_name}/app/secret-key" --with-decryption --query Parameter.Value --output text --region ${var.aws_region})"
    export ADMIN_USERNAME="$(aws ssm get-parameter --name "/${var.project_name}/app/admin-username" --with-decryption --query Parameter.Value --output text --region ${var.aws_region})"
    export ADMIN_PASSWORD_HASH="$(aws ssm get-parameter --name "/${var.project_name}/app/admin-password-hash" --with-decryption --query Parameter.Value --output text --region ${var.aws_region})"
    export DB_HOST="${var.db_host}"
    export DB_PORT="${var.db_port}"
    export DB_NAME="${var.db_name}"
    export DB_USER="${var.db_username}"

    venv/bin/python - <<'PYTHON'
    import os
    from dotenv import set_key

    path = "/opt/cloudapp/.env"
    for key in (
        "DB_HOST", "DB_PORT", "DB_NAME", "DB_USER", "DB_PASSWORD",
        "SECRET_KEY", "ADMIN_USERNAME", "ADMIN_PASSWORD_HASH"
    ):
        set_key(path, key, os.environ[key])
    PYTHON

    chmod 600 /opt/cloudapp/.env
    chown -R ec2-user:ec2-user /opt/cloudapp

    # Wait for RDS and initialize the application database
    cd /opt/cloudapp
    venv/bin/python init_db.py

    cat > /etc/systemd/system/cloudapp.service <<'SERVICE'
    [Unit]
    Description=Cloud Task Manager Flask Application
    After=network.target

    [Service]
    User=ec2-user
    Group=ec2-user
    WorkingDirectory=/opt/cloudapp
    EnvironmentFile=/opt/cloudapp/.env
    ExecStart=/opt/cloudapp/venv/bin/gunicorn --workers 2 --bind 0.0.0.0:5000 app:app
    Restart=always
    RestartSec=5

    [Install]
    WantedBy=multi-user.target
    SERVICE

    systemctl daemon-reload
    systemctl enable --now cloudapp
  USERDATA
  )

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags = merge(var.common_tags, {
      Name = "${var.project_name}-application"
    })
  }

  tags = merge(var.common_tags, {
    Name = "${var.project_name}-launch-template"
  })
}

resource "aws_autoscaling_group" "application" {
  name                = "${var.project_name}-asg"
  min_size            = 2
  desired_capacity    = 2
  max_size            = 4
  vpc_zone_identifier = var.application_subnet_ids

  target_group_arns = var.target_group_arns

  health_check_type         = "ELB"
  health_check_grace_period = 600

  launch_template {
    id      = aws_launch_template.application.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "${var.project_name}-instance"
    propagate_at_launch = true
  }

  dynamic "tag" {
    for_each = var.common_tags

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}
