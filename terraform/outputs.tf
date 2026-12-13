output "alb_url" {
  description = "서비스 주소"
  value       = "http://${aws_lb.main.dns_name}"
}

output "asg_name" {
  description = "앱 서버 ASG 이름"
  value       = aws_autoscaling_group.app.name
}

output "target_group_arn" {
  description = "ALB 타깃 그룹 ARN"
  value       = aws_lb_target_group.app.arn
}

output "db_identifier" {
  description = "RDS 식별자"
  value       = aws_db_instance.main.identifier
}

output "redis_group_id" {
  description = "ElastiCache 복제 그룹 ID"
  value       = aws_elasticache_replication_group.main.id
}

output "admin_secret_arn" {
  description = "관리자 토큰 시크릿 ARN(값이 아니라 위치만)"
  value       = aws_secretsmanager_secret.admin_token.arn
}

output "alb_logs_bucket" {
  description = "ALB 접근 로그 버킷"
  value       = aws_s3_bucket.alb_logs.id
}

output "flow_log_group" {
  description = "VPC 흐름 로그 그룹"
  value       = aws_cloudwatch_log_group.flow.name
}

output "dashboard_url" {
  description = "CloudWatch 대시보드"
  value       = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards:name=${aws_cloudwatch_dashboard.main.dashboard_name}"
}
