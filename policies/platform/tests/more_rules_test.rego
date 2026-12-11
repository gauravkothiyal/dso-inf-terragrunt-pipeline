# Remaining rule coverage: every rule id has a firing test (enforced by self-test.yml).
package platform.rules_test

import rego.v1

env_tags := {"tags_all": {"Environment": "stg"}}

test_enc001_ebs if fires(plan_input([rc("aws_ebs_volume.v", "aws_ebs_volume", ["create"], object.union(env_tags, {"encrypted": false}))]), "ENC001")

test_enc002_root_volume if fires(plan_input([rc("aws_instance.i", "aws_instance", ["create"], object.union(env_tags, {"root_block_device": [{"encrypted": false}]}))]), "ENC002")

test_enc004_aurora if fires(plan_input([rc("aws_rds_cluster.c", "aws_rds_cluster", ["create"], object.union(env_tags, {"storage_encrypted": false, "deletion_protection": true}))]), "ENC004")

test_enc005_efs if fires(plan_input([rc("aws_efs_file_system.f", "aws_efs_file_system", ["create"], object.union(env_tags, {"encrypted": false}))]), "ENC005")

test_enc007_short_backups if fires(plan_input([rc("aws_db_instance.db", "aws_db_instance", ["create"], object.union(env_tags, {"backup_retention_period": 1, "storage_encrypted": true}))]), "ENC007")

test_kms001_no_rotation if fires(plan_input([rc("aws_kms_key.k", "aws_kms_key", ["create"], object.union(env_tags, {"enable_key_rotation": false}))]), "KMS001")

test_kms001_quiet_asymmetric if quiet(plan_input([rc("aws_kms_key.k", "aws_kms_key", ["create"], object.union(env_tags, {"customer_master_key_spec": "RSA_2048"}))]), "KMS001")

test_s3004_sse_s3 if fires(plan_input([rc("aws_s3_bucket_server_side_encryption_configuration.e", "aws_s3_bucket_server_side_encryption_configuration", ["create"], {"rule": [{"apply_server_side_encryption_by_default": [{"sse_algorithm": "AES256"}]}]})]), "S3004")

test_s3005_no_sse_config if fires(plan_input([rc("aws_s3_bucket.b", "aws_s3_bucket", ["create"], env_tags)]), "S3005")

test_s3006_versioning_suspended if fires(plan_input([rc("aws_s3_bucket_versioning.v", "aws_s3_bucket_versioning", ["create"], {"versioning_configuration": [{"status": "Suspended"}]})]), "S3006")

test_pf009_platform_file if fires({"kind": "change", "change": {"files": [], "platform_files": ["aws/root.hcl"]}}, "PF009")

test_uc004_case_insensitive if quiet(unit_cfg("selfserve", {"tags": {"jiratask": "DEV-1", "service": "pbm"}}), "UC004")

test_pf005_quiet_sops_json if quiet(change([{"status": "M", "path": "aws/a/secrets.yaml", "content": "{\"k\": \"ENC[AES256_GCM,data:a]\", \"sops\": {\"mac\": \"ENC[AES256_GCM,data:b]\"}}"}]), "PF005")

test_uc001_quiet_registry_version if quiet(unit_cfg("protected", {"source": "tfr:///terraform-aws-modules/sqs/aws?version=4.2.1"}), "UC001")

test_uc001_registry_range_is_unpinned if fires(unit_cfg("protected", {"source": "tfr:///terraform-aws-modules/sqs/aws?version=~>4.0"}), "UC001")
