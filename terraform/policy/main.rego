# 선착 인프라 정책(Conftest / OPA). terraform show -json 으로 만든 plan을 검사한다.
# 실행: conftest test plan.json -p policy
package main

import rego.v1

# 만들어지거나 바뀌는 자원만 본다.
changes contains rc if {
	some rc in input.resource_changes
	some action in rc.change.actions
	action in {"create", "update"}
}

open_cidrs := {"0.0.0.0/0", "::/0"}

public_ports := {80, 443}

# 규칙 1: 인터넷 전체(0.0.0.0/0)에는 80/443만 연다. SSH(22) 등은 금지.
deny contains msg if {
	some rc in changes
	rc.type == "aws_vpc_security_group_ingress_rule"
	after := rc.change.after
	after.cidr_ipv4 in open_cidrs
	not after.from_port in public_ports
	msg := sprintf("[SG-OPEN] %s: 0.0.0.0/0에 %v번 포트를 열 수 없습니다(80/443만 허용)", [rc.address, after.from_port])
}

deny contains msg if {
	some rc in changes
	rc.type == "aws_vpc_security_group_ingress_rule"
	after := rc.change.after
	after.cidr_ipv4 in open_cidrs
	after.ip_protocol == "-1"
	msg := sprintf("[SG-OPEN] %s: 0.0.0.0/0에 모든 포트를 열 수 없습니다", [rc.address])
}

deny contains msg if {
	some rc in changes
	rc.type == "aws_security_group"
	some rule in rc.change.after.ingress
	some cidr in rule.cidr_blocks
	cidr in open_cidrs
	not rule.from_port in public_ports
	msg := sprintf("[SG-OPEN] %s: 인라인 규칙으로 0.0.0.0/0에 %v번 포트를 열 수 없습니다", [rc.address, rule.from_port])
}

# 규칙 2: 인스턴스 크기 상한(비용·폭주 방지). t3/t4g의 micro~medium만 허용.
allowed_instance_types := {"t3.micro", "t3.small", "t3.medium", "t4g.micro", "t4g.small", "t4g.medium"}

deny contains msg if {
	some rc in changes
	rc.type in {"aws_launch_template", "aws_instance"}
	itype := rc.change.after.instance_type
	not itype in allowed_instance_types
	msg := sprintf("[SIZE-CAP] %s: instance_type %s는 허용 목록 밖입니다", [rc.address, itype])
}

# 규칙 3: 데이터 저장소는 암호화하고 공개하지 않는다.
deny contains msg if {
	some rc in changes
	rc.type == "aws_db_instance"
	not rc.change.after.storage_encrypted
	msg := sprintf("[DATA-ENC] %s: storage_encrypted가 꺼져 있습니다", [rc.address])
}

deny contains msg if {
	some rc in changes
	rc.type == "aws_db_instance"
	rc.change.after.publicly_accessible
	msg := sprintf("[DATA-PUBLIC] %s: RDS를 공개할 수 없습니다", [rc.address])
}

deny contains msg if {
	some rc in changes
	rc.type == "aws_elasticache_replication_group"
	not rc.change.after.transit_encryption_enabled
	msg := sprintf("[DATA-ENC] %s: Redis 전송 구간 암호화가 꺼져 있습니다", [rc.address])
}

# 규칙 4: IMDSv2 강제(메타데이터로 자격 증명을 빼 가는 경로 차단).
deny contains msg if {
	some rc in changes
	rc.type == "aws_launch_template"
	some mo in rc.change.after.metadata_options
	mo.http_tokens != "required"
	msg := sprintf("[IMDSV2] %s: http_tokens는 required여야 합니다", [rc.address])
}

# 경고: S4 재현용 위험 설정이 켜져 있으면 알린다(실패시키지는 않음).
warn contains msg if {
	some rc in changes
	rc.type == "aws_vpc_security_group_egress_rule"
	rc.change.after.ip_protocol == "-1"
	rc.change.after.cidr_ipv4 in open_cidrs
	msg := sprintf("[EGRESS-OPEN] %s: 모든 아웃바운드가 열려 있습니다(S4 재현용 설정인지 확인)", [rc.address])
}
