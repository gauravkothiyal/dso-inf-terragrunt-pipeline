# S3: public access, ACLs, encryption, versioning, force_destroy.
package platform.rules

import rego.v1

import data.platform.lib.mk
import data.platform.lib.plan

pab_settings := ["block_public_acls", "block_public_policy", "ignore_public_acls", "restrict_public_buckets"]

finding contains mk.for_resource(
	"S3001", "critical", rc, sprintf("%s is false", [s]),
	"All four public access block settings must be true. Serve public content through CloudFront with origin access control.",
) if {
	some rc in plan.resources("aws_s3_bucket_public_access_block")
	some s in pab_settings
	object.get(plan.values(rc), s, true) == false
}

# Paired by module path + resource name, or by the bucket attribute when it is already known.
companion(bucket, type) if {
	some other in plan.resources(type)
	plan.same_resource(other, bucket)
}

companion(bucket, type) if {
	some other in plan.resources(type)
	b := object.get(plan.values(bucket), "bucket", null)
	is_string(b)
	object.get(plan.values(other), "bucket", null) == b
}

finding contains mk.for_resource(
	"S3002", "high", rc, "no aws_s3_bucket_public_access_block for this bucket in the plan",
	"Add one with all four settings true; account-level settings can change independently of this bucket.",
) if {
	some rc in plan.resources("aws_s3_bucket")
	"create" in rc.change.actions
	not companion(rc, "aws_s3_bucket_public_access_block")
}

finding contains mk.for_resource(
	"S3003", "critical", rc, sprintf("ACL is %q", [acl]),
	"Public ACLs expose objects to everyone; authenticated-read means every AWS account, not yours.",
) if {
	some rc in plan.resources("aws_s3_bucket_acl")
	acl := object.get(plan.values(rc), "acl", "")
	acl in {"public-read", "public-read-write", "authenticated-read"}
}

finding contains mk.for_resource(
	"S3004", "medium", rc, "uses SSE-S3 (AES256) rather than SSE-KMS",
	"SSE-KMS gives a key policy, revocable grants and CloudTrail visibility of key use.",
) if {
	some rc in plan.resources("aws_s3_bucket_server_side_encryption_configuration")
	some rule in object.get(plan.values(rc), "rule", [])
	some sse in object.get(rule, "apply_server_side_encryption_by_default", [])
	sse.sse_algorithm == "AES256"
}

finding contains mk.for_resource(
	"S3005", "medium", rc, "no server-side encryption configuration for this bucket in the plan",
	"Add aws_s3_bucket_server_side_encryption_configuration with aws:kms.",
) if {
	some rc in plan.resources("aws_s3_bucket")
	"create" in rc.change.actions
	not companion(rc, "aws_s3_bucket_server_side_encryption_configuration")
}

finding contains mk.for_resource(
	"S3006", "low", rc, "versioning is not enabled",
	"Without versioning an overwrite or delete is unrecoverable; add a lifecycle rule if cost is the concern.",
) if {
	some rc in plan.resources("aws_s3_bucket_versioning")
	some vc in object.get(plan.values(rc), "versioning_configuration", [])
	vc.status != "Enabled"
}

finding contains mk.for_resource(
	"S3007", "high", rc, "force_destroy is true",
	"force_destroy lets a delete empty the bucket first. Keep it false outside throwaway environments.",
) if {
	some rc in plan.resources("aws_s3_bucket")
	object.get(plan.values(rc), "force_destroy", false) == true
}
