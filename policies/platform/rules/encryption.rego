# Encryption at rest and datastore exposure, scoped to types where "unencrypted" is actually possible.
package platform.rules

import rego.v1

import data.platform.lib.mk
import data.platform.lib.plan

unencrypted(rc, attr) if {
	not plan.unknown(rc, attr)
	object.get(plan.values(rc), attr, false) != true
}

finding contains mk.for_resource("ENC001", "high", rc, "volume is not encrypted", "Set encrypted = true.") if {
	some rc in plan.resources("aws_ebs_volume")
	unencrypted(rc, "encrypted")
}

finding contains mk.for_resource(
	"ENC002", "high", rc, "root block device is not encrypted",
	"Set root_block_device.encrypted = true; unencrypted roots also produce unencrypted snapshots and AMIs.",
) if {
	some rc in plan.resources("aws_instance")
	some bd in object.get(plan.values(rc), "root_block_device", [])
	object.get(bd, "encrypted", false) != true
}

finding contains mk.for_resource(
	"ENC003", "high", rc, "storage is not encrypted",
	"storage_encrypted cannot be changed on a live instance; fixing it later is snapshot, copy, restore, downtime.",
) if {
	some rc in plan.resources("aws_db_instance")
	unencrypted(rc, "storage_encrypted")
}

finding contains mk.for_resource(
	"ENC004", "high", rc, "cluster storage is not encrypted",
	"storage_encrypted is immutable on an existing cluster.",
) if {
	some t in {"aws_rds_cluster", "aws_docdb_cluster", "aws_neptune_cluster"}
	some rc in plan.resources(t)
	unencrypted(rc, "storage_encrypted")
}

finding contains mk.for_resource("ENC005", "high", rc, "file system is not encrypted", "Set encrypted = true; immutable after creation.") if {
	some rc in plan.resources("aws_efs_file_system")
	unencrypted(rc, "encrypted")
}

finding contains mk.for_resource(
	"ENC006", "critical", rc, "database is publicly accessible",
	"Set publicly_accessible = false and reach it from inside the VPC.",
) if {
	some t in {"aws_db_instance", "aws_rds_cluster_instance"}
	some rc in plan.resources(t)
	object.get(plan.values(rc), "publicly_accessible", false) == true
}

finding contains mk.for_resource(
	"ENC007", "low", rc, sprintf("backup retention is %v day(s)", [r]),
	"Under 7 days leaves no clean restore point for a problem found a week later.",
) if {
	some rc in plan.resources("aws_db_instance")
	r := object.get(plan.values(rc), "backup_retention_period", 0)
	is_number(r)
	r < 7
}

finding contains mk.for_resource(
	"ENC008", "high", rc, "deletion_protection is off",
	"Turn it on for databases that hold real data; it is the last guard against a mistaken destroy.",
) if {
	some t in {"aws_db_instance", "aws_rds_cluster"}
	some rc in plan.resources(t)
	not plan.unknown(rc, "deletion_protection")
	object.get(plan.values(rc), "deletion_protection", false) != true
}

finding contains mk.for_resource(
	"KMS001", "medium", rc, "key rotation is disabled",
	"Set enable_key_rotation = true for symmetric keys.",
) if {
	some rc in plan.resources("aws_kms_key")
	object.get(plan.values(rc), "customer_master_key_spec", "SYMMETRIC_DEFAULT") == "SYMMETRIC_DEFAULT"
	object.get(plan.values(rc), "enable_key_rotation", false) != true
}
