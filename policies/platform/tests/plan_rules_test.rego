# Each plan rule fires on the case it exists for and stays quiet on the legitimate neighbour.
package platform.rules_test

import rego.v1

tagged := {"tags_all": {"Environment": "stg"}}

# ── IAM ──────────────────────────────────────────────────────────────────────
policy_doc(stmts) := json.marshal({"Version": "2012-10-17", "Statement": stmts})

test_iam001_admin_policy if fires(plan_input([rc("aws_iam_policy.p", "aws_iam_policy", ["create"], object.union(tagged, {"policy": policy_doc([{"Effect": "Allow", "Action": "*", "Resource": "*"}])}))]), "IAM001")

test_iam001_quiet_scoped if quiet(plan_input([rc("aws_iam_policy.p", "aws_iam_policy", ["create"], object.union(tagged, {"policy": policy_doc([{"Effect": "Allow", "Action": "s3:GetObject", "Resource": "arn:aws:s3:::b/*"}])}))]), "IAM001")

test_iam003_passrole_star if fires(plan_input([rc("aws_iam_policy.p", "aws_iam_policy", ["create"], {"policy": policy_doc([{"Effect": "Allow", "Action": ["iam:PassRole"], "Resource": "*"}])})]), "IAM003")

test_iam004_open_trust if fires(plan_input([rc("aws_iam_role.r", "aws_iam_role", ["create"], {"assume_role_policy": policy_doc([{"Effect": "Allow", "Principal": {"AWS": "*"}, "Action": "sts:AssumeRole"}])})]), "IAM004")

test_iam004_quiet_with_condition if quiet(plan_input([rc("aws_iam_role.r", "aws_iam_role", ["create"], {"assume_role_policy": policy_doc([{"Effect": "Allow", "Principal": {"AWS": "*"}, "Action": "sts:AssumeRole", "Condition": {"StringEquals": {"aws:PrincipalOrgID": "o-1"}}}])})]), "IAM004")

test_iam005_computed if fires({"unit": unit("selfserve"), "plan": {"resource_changes": [{"address": "aws_iam_policy.c", "type": "aws_iam_policy", "name": "c", "change": {"actions": ["create"], "after": {}, "after_unknown": {"policy": true}}}]}}, "IAM005")

# ── S3 ───────────────────────────────────────────────────────────────────────
test_s3001_pab_false if fires(plan_input([rc("aws_s3_bucket_public_access_block.this", "aws_s3_bucket_public_access_block", ["create"], {"block_public_acls": false})]), "S3001")

test_s3002_bucket_without_pab if fires(plan_input([rc("aws_s3_bucket.this", "aws_s3_bucket", ["create"], tagged)]), "S3002")

test_s3002_quiet_paired_in_module if quiet(
	plan_input([
		object.union(rc("module.b.aws_s3_bucket.this", "aws_s3_bucket", ["create"], tagged), {"module_address": "module.b"}),
		object.union(rc("module.b.aws_s3_bucket_public_access_block.this", "aws_s3_bucket_public_access_block", ["create"], {}), {"module_address": "module.b"}),
	]),
	"S3002",
)

test_s3003_public_acl if fires(plan_input([rc("aws_s3_bucket_acl.a", "aws_s3_bucket_acl", ["create"], {"acl": "public-read"})]), "S3003")

test_s3007_force_destroy if fires(plan_input([rc("aws_s3_bucket.this", "aws_s3_bucket", ["update"], object.union(tagged, {"force_destroy": true}))]), "S3007")

# ── Encryption / datastores ──────────────────────────────────────────────────
test_enc003_rds_unencrypted if fires(plan_input([rc("aws_db_instance.db", "aws_db_instance", ["create"], object.union(tagged, {"storage_encrypted": false}))]), "ENC003")

test_enc003_quiet_when_unknown if quiet({"unit": unit("selfserve"), "plan": {"resource_changes": [{"address": "aws_db_instance.db", "type": "aws_db_instance", "name": "db", "change": {"actions": ["create"], "after": tagged, "after_unknown": {"storage_encrypted": true}}}]}}, "ENC003")

test_enc006_public_db if fires(plan_input([rc("aws_db_instance.db", "aws_db_instance", ["create"], object.union(tagged, {"publicly_accessible": true, "storage_encrypted": true}))]), "ENC006")

test_enc008_no_deletion_protection if fires(plan_input([rc("aws_db_instance.db", "aws_db_instance", ["create"], object.union(tagged, {"deletion_protection": false}))]), "ENC008")

# ── Network ──────────────────────────────────────────────────────────────────
test_net001_ssh_world if fires(plan_input([rc("aws_security_group.s", "aws_security_group", ["create"], object.union(tagged, {"ingress": [{"from_port": 22, "to_port": 22, "protocol": "tcp", "cidr_blocks": ["0.0.0.0/0"]}]}))]), "NET001")

test_net001_quiet_https_world if quiet(plan_input([rc("aws_security_group.s", "aws_security_group", ["create"], object.union(tagged, {"ingress": [{"from_port": 443, "to_port": 443, "protocol": "tcp", "cidr_blocks": ["0.0.0.0/0"]}]}))]), "NET001")

test_net001_ipv6_rule if fires(plan_input([rc("aws_vpc_security_group_ingress_rule.r", "aws_vpc_security_group_ingress_rule", ["create"], {"cidr_ipv6": "::/0", "from_port": 5432, "to_port": 5432, "ip_protocol": "tcp"})]), "NET001")

test_net002_all_open if fires(plan_input([rc("aws_security_group.s", "aws_security_group", ["create"], object.union(tagged, {"ingress": [{"from_port": 0, "to_port": 0, "protocol": "-1", "cidr_blocks": ["0.0.0.0/0"]}]}))]), "NET002")

# ── Destructive ──────────────────────────────────────────────────────────────
test_dst001_replace_db if fires(plan_input([rc("aws_db_instance.db", "aws_db_instance", ["delete", "create"], tagged)]), "DST001")

test_dst001_delete_bucket if fires(plan_input([rc("aws_s3_bucket.b", "aws_s3_bucket", ["delete"], null)]), "DST001")

test_dst001_quiet_on_destroy_run if quiet(object.union(plan_input([rc("aws_db_instance.db", "aws_db_instance", ["delete"], null)]), {"context": {"destroy": true}}), "DST001")

test_dst001_quiet_stateless if quiet(plan_input([rc("aws_security_group.s", "aws_security_group", ["delete", "create"], tagged)]), "DST001")

test_dst002_mass_delete if fires(
	plan_input([
		rc("aws_sqs_queue.a", "aws_sqs_queue", ["delete"], null),
		rc("aws_sqs_queue.b", "aws_sqs_queue", ["delete"], null),
		rc("aws_sqs_queue.c", "aws_sqs_queue", ["delete"], null),
	]),
	"DST002",
)

# ── Tags ─────────────────────────────────────────────────────────────────────
test_tag001_missing if fires(plan_input([rc("aws_sqs_queue.q", "aws_sqs_queue", ["create"], {"tags_all": {"Owner": "x"}})]), "TAG001")

test_tag001_quiet_untaggable if quiet(plan_input([rc("aws_iam_role_policy_attachment.a", "aws_iam_role_policy_attachment", ["create"], {})]), "TAG001")

test_tag002_empty if fires(plan_input([rc("aws_sqs_queue.q", "aws_sqs_queue", ["create"], {"tags_all": {"Environment": ""}})]), "TAG002")

# ── Provider / toolchain ─────────────────────────────────────────────────────
provider_plan(exprs, version) := {"unit": unit("selfserve"), "plan": {
	"terraform_version": version, "resource_changes": [],
	"configuration": {"provider_config": {"aws": {"name": "aws", "expressions": exprs}}},
}}

test_prv001_static_keys if fires(provider_plan({"access_key": {"constant_value": "AKIA..."}, "region": {"constant_value": "us-east-1"}}, "1.15.8"), "PRV001")

test_prv002_region if fires(provider_plan({"region": {"constant_value": "eu-west-1"}}, "1.15.8"), "PRV002")

test_prv002_quiet_allowed_region if quiet(provider_plan({"region": {"constant_value": "us-east-2"}}, "1.15.8"), "PRV002")

test_tf001_version if fires(provider_plan({}, "1.16.0"), "TF001")
