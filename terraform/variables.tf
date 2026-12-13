variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-southeast-2"
}

variable "project" {
  description = "자원 이름 앞에 붙는 프로젝트 이름"
  type        = string
  default     = "seonchak"
}

variable "owner" {
  description = "Owner 태그 값"
  type        = string
  default     = "student"
}

variable "vpc_cidr" {
  description = "VPC CIDR"
  type        = string
  default     = "10.20.0.0/16"
}

variable "az_count" {
  description = "사용할 가용 영역 수(2 이상)"
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count는 2~3이어야 합니다(이중화)."
  }
}

variable "allowed_http_cidrs" {
  description = "ALB 80 포트에 접근할 수 있는 CIDR 목록"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "nat_per_az" {
  description = "true면 AZ마다 NAT 게이트웨이(가용성↑, 비용↑). false면 1개(비용 우선)"
  type        = bool
  default     = false
}

# ---------- 앱 서버 ----------
variable "instance_type" {
  description = "앱 서버 인스턴스 타입(정책: t3/t4g의 micro~medium만 허용)"
  type        = string
  default     = "t3.small"
}

variable "asg_min" {
  description = "ASG 최소 대수"
  type        = number
  default     = 2
}

variable "asg_desired" {
  description = "ASG 희망 대수"
  type        = number
  default     = 2
}

variable "asg_max" {
  description = "ASG 최대 대수"
  type        = number
  default     = 4
}

variable "cpu_target" {
  description = "ASG 목표 추적 CPU 사용률(%)"
  type        = number
  default     = 50
}

variable "cache_enabled" {
  description = "이벤트 목록 Redis 캐시 사용 여부(부하 시험 전/후 비교용)"
  type        = bool
  default     = true
}

variable "redis_gate" {
  description = "Redis 좌석 선차감 사용 여부(부하 시험 전/후 비교용)"
  type        = bool
  default     = true
}

# ---------- 헬스 체크(S1 시나리오에서 조정) ----------
variable "hc_interval" {
  description = "ALB 헬스 체크 간격(초)"
  type        = number
  default     = 5
}

variable "hc_timeout" {
  description = "ALB 헬스 체크 타임아웃(초)"
  type        = number
  default     = 2
}

variable "hc_unhealthy_threshold" {
  description = "비정상 판정까지 연속 실패 횟수"
  type        = number
  default     = 2
}

variable "hc_healthy_threshold" {
  description = "정상 판정까지 연속 성공 횟수"
  type        = number
  default     = 2
}

variable "deregistration_delay" {
  description = "타깃 해제 대기(초)"
  type        = number
  default     = 10
}

# ---------- 데이터 계층 ----------
variable "db_instance_class" {
  description = "RDS 인스턴스 클래스"
  type        = string
  default     = "db.t4g.micro"
}

variable "db_multi_az" {
  description = "RDS Multi-AZ(대기 복제본 + 자동 페일오버)"
  type        = bool
  default     = true
}

variable "db_backup_retention_days" {
  description = "RDS 자동 백업 보존 일수(PITR 가능 기간)"
  type        = number
  default     = 7
}

variable "db_deletion_protection" {
  description = "RDS 삭제 보호(운영은 true, 과제는 destroy 재현을 위해 false)"
  type        = bool
  default     = false
}

variable "redis_node_type" {
  description = "ElastiCache 노드 타입"
  type        = string
  default     = "cache.t4g.micro"
}

# ---------- 운영 ----------
variable "alert_email" {
  description = "경보·예산 알림을 받을 이메일(빈 값이면 구독을 만들지 않음)"
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  description = "월 예산(USD). 80% 실제, 100% 예측 시 알림"
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "CloudWatch 로그 보존 일수"
  type        = number
  default     = 30
}

# ---------- S4 시나리오 재현용(기본값은 안전한 쪽) ----------
variable "insecure_token_in_user_data" {
  description = "S4 재현용: true면 관리자 토큰을 user_data에 평문으로 넣는다(사고 전 상태)"
  type        = bool
  default     = false
}

variable "insecure_open_egress" {
  description = "S4 재현용: true면 앱 서버 아웃바운드를 전부 연다(사고 전 상태)"
  type        = bool
  default     = false
}

variable "admin_token_version" {
  description = "관리자 토큰 버전. 값을 바꾸면 토큰이 새로 발급된다(유출 시 교체)"
  type        = number
  default     = 1
}
