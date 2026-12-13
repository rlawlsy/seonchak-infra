# ---------- RDS PostgreSQL (Multi-AZ) ----------
resource "aws_db_subnet_group" "main" {
  name       = "${local.name}-db"
  subnet_ids = aws_subnet.data[*].id
}

resource "aws_db_parameter_group" "pg" {
  name   = "${local.name}-pg16"
  family = "postgres16"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }
}

resource "aws_db_instance" "main" {
  identifier     = "${local.name}-db"
  engine         = "postgres"
  engine_version = "16"
  instance_class = var.db_instance_class

  db_name                     = "seonchak"
  username                    = "seonchak_admin"
  manage_master_user_password = true

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  multi_az               = var.db_multi_az
  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.pg.name

  backup_retention_period = var.db_backup_retention_days
  backup_window           = "18:00-18:30" # UTC, KST 03:00
  maintenance_window      = "sun:19:00-sun:19:30"
  copy_tags_to_snapshot   = true

  enabled_cloudwatch_logs_exports     = ["postgresql"]
  iam_database_authentication_enabled = true
  auto_minor_version_upgrade          = true

  # 과제 환경: destroy 후 재생성을 위해 삭제 보호와 최종 스냅샷을 끈다(운영에서는 켠다).
  #trivy:ignore:AWS-0177
  deletion_protection = var.db_deletion_protection
  skip_final_snapshot = true
  apply_immediately   = true
}

# ---------- ElastiCache Redis (기본 + 복제본, 자동 페일오버) ----------
resource "aws_elasticache_subnet_group" "main" {
  name       = "${local.name}-redis"
  subnet_ids = aws_subnet.data[*].id
}

resource "aws_elasticache_replication_group" "main" {
  replication_group_id = "${local.name}-redis"
  description          = "Seonchak cache and seat gate"
  engine               = "redis"
  engine_version       = "7.1"
  node_type            = var.redis_node_type
  port                 = 6379

  num_cache_clusters         = 2
  automatic_failover_enabled = true
  multi_az_enabled           = true

  subnet_group_name  = aws_elasticache_subnet_group.main.name
  security_group_ids = [aws_security_group.redis.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true

  snapshot_retention_limit = 1
  snapshot_window          = "17:00-18:00"
  apply_immediately        = true
}
