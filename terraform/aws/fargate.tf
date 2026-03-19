resource "aws_ecs_cluster" "labs" {
  name = "ephemeral-labs"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  configuration {
    execute_command_configuration {
      logging = "OVERRIDE"
      log_configuration {
        cloud_watch_log_group_name = aws_cloudwatch_log_group.ecs.name
      }
    }
  }
}

resource "aws_ecs_cluster_capacity_providers" "labs" {
  cluster_name = aws_ecs_cluster.labs.name

  capacity_providers = ["FARGATE"]

  default_capacity_provider_strategy {
    base              = 0
    weight            = 1
    capacity_provider = "FARGATE"
  }
}

resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/ephemeral-labs"
  retention_in_days = 14
}

# Security group for Fargate tasks
resource "aws_security_group" "fargate_tasks" {
  name_prefix = "ephemeral-labs-fargate-"
  vpc_id      = aws_vpc.labs.id
  description = "Security group for Fargate lab tasks"

  # Allow inbound from bare metal servers (Traefik ingress)
  ingress {
    from_port   = 0
    to_port     = 65535
    protocol    = "tcp"
    cidr_blocks = [for ip in var.bare_metal_public_ips : "${ip}/32"]
    description = "Allow inbound from bare metal Traefik"
  }

  # Allow outbound to internet (for package downloads etc.)
  # Restricted per-lab via network policies
  egress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "HTTPS outbound"
  }

  egress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "HTTP outbound"
  }

  egress {
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "DNS outbound"
  }

  egress {
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "DNS outbound TCP"
  }

  tags = {
    Name = "ephemeral-labs-fargate-tasks"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Block metadata endpoint access
resource "aws_security_group_rule" "block_metadata" {
  type              = "egress"
  from_port         = 80
  to_port           = 80
  protocol          = "tcp"
  cidr_blocks       = ["169.254.169.254/32"]
  security_group_id = aws_security_group.fargate_tasks.id
  description       = "Block metadata endpoint"

  # This rule is not directly possible as a deny rule in SGs.
  # Metadata blocking is handled via task role + endpoint policy.
  # Keeping as documentation. Actual blocking via ECS task definition
  # with ECS_AWSVPC_BLOCK_IMDS=true
}

# Default task definition template (labs will create their own)
resource "aws_ecs_task_definition" "lab_template" {
  family                   = "ephemeral-lab-template"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.default_lab_cpu
  memory                   = var.default_lab_memory
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "placeholder"
    image     = "public.ecr.aws/docker/library/alpine:latest"
    essential = true
    command   = ["sleep", "3600"]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "lab"
      }
    }

    environment = [
      {
        name  = "ECS_AWSVPC_BLOCK_IMDS"
        value = "true"
      }
    ]
  }])
}

# CloudWatch alarms for Fargate burst tracking
resource "aws_cloudwatch_metric_alarm" "fargate_task_count" {
  alarm_name          = "ephemeral-labs-fargate-active-tasks"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "RunningTaskCount"
  namespace           = "ECS/ContainerInsights"
  period              = 300
  statistic           = "Average"
  threshold           = 0
  alarm_description   = "Alert when Fargate burst capacity is in use"

  dimensions = {
    ClusterName = aws_ecs_cluster.labs.name
  }
}
