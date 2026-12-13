# 접근 경로: 인터넷 → ALB(80) → 앱(8080) → RDS(5432) / Redis(6379)
# 각 계층은 바로 앞 계층의 보안 그룹에서 온 트래픽만 받는다. SSH는 열지 않고 SSM으로만 접속한다.

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "Internet to ALB HTTP"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  for_each          = toset(var.allowed_http_cidrs)
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from allowed CIDR"
  cidr_ipv4         = each.value
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "ALB to app port"
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = 8080
  to_port                      = 8080
  ip_protocol                  = "tcp"
}

resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "App servers, only from ALB"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-app" }
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "App port from ALB"
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = 8080
  to_port                      = 8080
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "app_to_db" {
  security_group_id            = aws_security_group.app.id
  description                  = "App to PostgreSQL"
  referenced_security_group_id = aws_security_group.db.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "app_to_redis" {
  security_group_id            = aws_security_group.app.id
  description                  = "App to Redis"
  referenced_security_group_id = aws_security_group.redis.id
  from_port                    = 6379
  to_port                      = 6379
  ip_protocol                  = "tcp"
}

# HTTPS만 밖으로(패키지 저장소, AWS API: SSM·Secrets Manager). S4 개선 후 상태.
# dnf·npm 저장소 IP가 고정되지 않아 0.0.0.0/0:443은 남긴다(대안: 프록시·VPC 엔드포인트).
#trivy:ignore:AWS-0104
resource "aws_vpc_security_group_egress_rule" "app_https" {
  count             = var.insecure_open_egress ? 0 : 1
  security_group_id = aws_security_group.app.id
  description       = "HTTPS out for packages and AWS APIs"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# S4 재현용 사고 전 상태: 모든 아웃바운드 허용.
#trivy:ignore:AWS-0104
resource "aws_vpc_security_group_egress_rule" "app_all" {
  count             = var.insecure_open_egress ? 1 : 0
  security_group_id = aws_security_group.app.id
  description       = "INSECURE demo: all egress"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "PostgreSQL, only from app"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-db" }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from app"
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
}

resource "aws_security_group" "redis" {
  name        = "${local.name}-redis"
  description = "Redis, only from app"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-redis" }
}

resource "aws_vpc_security_group_ingress_rule" "redis_from_app" {
  security_group_id            = aws_security_group.redis.id
  description                  = "Redis from app"
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = 6379
  to_port                      = 6379
  ip_protocol                  = "tcp"
}

# ---------- 시크릿 ----------
# DB 비밀번호는 RDS가 Secrets Manager에 직접 만들고 관리한다(manage_master_user_password).
# 관리자 토큰은 여기서 만들어 Secrets Manager에 둔다. 버전을 올리면 새 토큰으로 교체된다.
resource "random_password" "admin_token" {
  length  = 40
  special = false
  keepers = { version = var.admin_token_version }
}

resource "aws_secretsmanager_secret" "admin_token" {
  name_prefix             = "${local.name}-admin-token-"
  description             = "Seonchak admin API token"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "admin_token" {
  secret_id     = aws_secretsmanager_secret.admin_token.id
  secret_string = random_password.admin_token.result
}

# ---------- 앱 서버 IAM(최소 권한) ----------
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "app" {
  name               = "${local.name}-app"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# SSM 세션 매니저로만 접속(SSH 키·22번 포트 없음).
resource "aws_iam_role_policy_attachment" "app_ssm" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "app_secrets" {
  statement {
    sid     = "ReadOnlyOwnSecrets"
    actions = ["secretsmanager:GetSecretValue"]
    resources = [
      aws_db_instance.main.master_user_secret[0].secret_arn,
      aws_secretsmanager_secret.admin_token.arn,
    ]
  }
}

resource "aws_iam_role_policy" "app_secrets" {
  name   = "read-app-secrets"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app_secrets.json
}

resource "aws_iam_instance_profile" "app" {
  name = "${local.name}-app"
  role = aws_iam_role.app.name
}
