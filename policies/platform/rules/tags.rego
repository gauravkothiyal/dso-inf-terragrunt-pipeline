# Required resource tags, read from tags_all so provider default_tags count.
package platform.rules

import rego.v1

import data.platform.lib.mk
import data.platform.lib.plan

# Types verified to have no tags argument in the AWS provider.
untaggable := {
	"aws_iam_role_policy_attachment", "aws_iam_policy_attachment", "aws_iam_role_policy",
	"aws_s3_bucket_public_access_block", "aws_s3_bucket_versioning",
	"aws_s3_bucket_server_side_encryption_configuration", "aws_s3_bucket_policy",
	"aws_s3_bucket_lifecycle_configuration", "aws_s3_bucket_ownership_controls", "aws_s3_bucket_acl",
	"aws_security_group_rule", "aws_route", "aws_route_table_association",
	"aws_main_route_table_association", "aws_network_acl_association", "aws_kms_alias",
	"aws_lambda_permission", "aws_sqs_queue_policy", "aws_sqs_queue_redrive_policy", "aws_sqs_queue_redrive_allow_policy", "aws_sns_topic_policy", "aws_sns_topic_subscription",
	"aws_cloudwatch_event_target", "aws_ebs_encryption_by_default", "aws_ebs_default_kms_key",
	"aws_iam_user_policy_attachment", "aws_iam_group_policy_attachment", "aws_route53_record",
	"aws_secretsmanager_secret_version", "aws_ssm_parameter_version",
	"aws_lb_target_group_attachment", "aws_autoscaling_attachment", "aws_vpc_endpoint_route_table_association",
	"aws_eks_access_policy_association",
}

taggable(t) if {
	startswith(t, "aws_")
	not t in untaggable
}

finding contains mk.for_resource(
	"TAG001", "low", rc, sprintf("missing required tag %q", [t]),
	"Set it through the unit's tags input (common.hcl / environment.hcl / additional_tags).",
) if {
	some rc in plan.changed
	taggable(rc.type)
	not plan.unknown(rc, "tags_all")
	some t in object.get(pipeline_doc, "required_tags", [])
	not plan.tags(rc)[t]
}

finding contains mk.for_resource(
	"TAG002", "low", rc, sprintf("tag %q is empty", [t]),
	"An empty tag identifies nothing; give it a real value.",
) if {
	some rc in plan.changed
	taggable(rc.type)
	some t in object.get(pipeline_doc, "required_tags", [])
	plan.tags(rc)[t] == ""
}
