package main

import rego.v1

rc(type, after) := {"address": sprintf("%s.t", [type]), "type": type, "change": {"actions": ["create"], "after": after}}

test_ssh_open_denied if {
	count(deny) == 1 with input as {"resource_changes": [rc("aws_vpc_security_group_ingress_rule", {"cidr_ipv4": "0.0.0.0/0", "from_port": 22, "ip_protocol": "tcp"})]}
}

test_http_open_allowed if {
	count(deny) == 0 with input as {"resource_changes": [rc("aws_vpc_security_group_ingress_rule", {"cidr_ipv4": "0.0.0.0/0", "from_port": 80, "ip_protocol": "tcp"})]}
}

test_big_instance_denied if {
	count(deny) == 1 with input as {"resource_changes": [rc("aws_launch_template", {"instance_type": "m5.4xlarge", "metadata_options": [{"http_tokens": "required"}]})]}
}

test_small_instance_allowed if {
	count(deny) == 0 with input as {"resource_changes": [rc("aws_launch_template", {"instance_type": "t3.small", "metadata_options": [{"http_tokens": "required"}]})]}
}

test_imdsv1_denied if {
	count(deny) == 1 with input as {"resource_changes": [rc("aws_launch_template", {"instance_type": "t3.small", "metadata_options": [{"http_tokens": "optional"}]})]}
}

test_unencrypted_public_db_denied if {
	count(deny) == 2 with input as {"resource_changes": [rc("aws_db_instance", {"storage_encrypted": false, "publicly_accessible": true})]}
}

test_redis_plaintext_denied if {
	count(deny) == 1 with input as {"resource_changes": [rc("aws_elasticache_replication_group", {"transit_encryption_enabled": false})]}
}

test_open_egress_warns if {
	count(warn) == 1 with input as {"resource_changes": [rc("aws_vpc_security_group_egress_rule", {"cidr_ipv4": "0.0.0.0/0", "ip_protocol": "-1"})]}
}
