data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  app_dir = "${path.module}/../app"
  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", {
    region            = var.region
    server_js         = base64gzip(file("${local.app_dir}/server.js"))
    package_json      = base64gzip(file("${local.app_dir}/package.json"))
    package_lock      = base64gzip(file("${local.app_dir}/package-lock.json"))
    db_host           = aws_db_instance.main.address
    db_secret_arn     = aws_db_instance.main.master_user_secret[0].secret_arn
    admin_secret_arn  = aws_secretsmanager_secret.admin_token.arn
    redis_host        = aws_elasticache_replication_group.main.primary_endpoint_address
    cache_enabled     = var.cache_enabled
    redis_gate        = var.redis_gate
    insecure_token    = var.insecure_token_in_user_data
    admin_token_plain = var.insecure_token_in_user_data ? random_password.admin_token.result : ""
  })
}

resource "aws_launch_template" "app" {
  name_prefix   = "${local.name}-app-"
  image_id      = data.aws_ssm_parameter.al2023.value
  instance_type = var.instance_type
  user_data     = base64encode(local.user_data)

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.app.id]
  }

  # IMDSv2만 허용(SSRF로 자격 증명을 빼 가는 경로 차단).
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 8
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = true
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${local.name}-app" }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${local.name}-app" }
  }
}

resource "aws_autoscaling_group" "app" {
  name                      = "${local.name}-app"
  min_size                  = var.asg_min
  max_size                  = var.asg_max
  desired_capacity          = var.asg_desired
  vpc_zone_identifier       = aws_subnet.app[*].id
  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 180
  default_instance_warmup   = 120

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
      instance_warmup        = 120
    }
  }

  enabled_metrics = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupTotalInstances"]

  tag {
    key                 = "Name"
    value               = "${local.name}-app"
    propagate_at_launch = true
  }

  # NAT 경로가 없으면 부트스트랩(dnf, npm)이 실패하므로 먼저 만든다.
  depends_on = [aws_route_table_association.app, aws_nat_gateway.main]
}

resource "aws_autoscaling_policy" "cpu" {
  name                   = "${local.name}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.cpu_target
  }
}
