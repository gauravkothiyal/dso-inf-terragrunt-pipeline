# IAM: deny the wildcards and escalation paths that matter, warn on what cannot be read.
package platform.rules

import rego.v1

import data.platform.lib.mk
import data.platform.lib.plan

policy_types := {"aws_iam_policy", "aws_iam_role_policy", "aws_iam_user_policy", "aws_iam_group_policy"}

iam_statements contains {"rc": rc, "stmt": stmt} if {
	some rc in plan.changed
	rc.type in policy_types
	raw := plan.values(rc).policy
	is_string(raw)
	doc := json.unmarshal(raw)
	some stmt in plan.as_array(doc.Statement)
	stmt.Effect == "Allow"
}

wild(v) if v == "*"

wild(v) if {
	is_array(v)
	"*" in v
}

finding contains mk.for_resource(
	"IAM001", "critical", e.rc, "grants Action \"*\" on Resource \"*\"",
	"This is administrator access. List the actions the workload calls.",
) if {
	some e in iam_statements
	wild(e.stmt.Action)
	wild(object.get(e.stmt, "Resource", ""))
}

finding contains mk.for_resource(
	"IAM002", "high", e.rc, sprintf("grants %q on every resource", [a]),
	"Scope Resource to specific ARNs; a service wildcard on * reaches other teams' resources.",
) if {
	some e in iam_statements
	some a in plan.as_array(e.stmt.Action)
	endswith(a, ":*")
	wild(object.get(e.stmt, "Resource", ""))
}

escalation := {
	"iam:PassRole", "iam:CreatePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:AttachRolePolicy",
	"iam:PutRolePolicy", "iam:UpdateAssumeRolePolicy", "iam:CreateAccessKey", "iam:AttachUserPolicy",
	"iam:PutUserPolicy", "sts:AssumeRole", "iam:*",
}

finding contains mk.for_resource(
	"IAM003", "critical", e.rc, sprintf("allows %s on every resource", [a]),
	"Privilege-escalation path. Scope Resource to named role ARNs; for iam:PassRole add an iam:PassedToService condition.",
) if {
	some e in iam_statements
	some a in plan.as_array(e.stmt.Action)
	a in escalation
	wild(object.get(e.stmt, "Resource", ""))
}

finding contains mk.for_resource(
	"IAM004", "critical", rc, "trust policy lets any AWS principal assume the role with no condition",
	"Name the principals or add a Condition (aws:PrincipalOrgID, sts:ExternalId).",
) if {
	some rc in plan.resources("aws_iam_role")
	raw := plan.values(rc).assume_role_policy
	is_string(raw)
	some stmt in plan.as_array(json.unmarshal(raw).Statement)
	stmt.Effect == "Allow"
	is_object(stmt.Principal)
	wild(object.get(stmt.Principal, "AWS", ""))
	not stmt.Condition
}

finding contains mk.for_resource(
	"IAM005", "info", rc, "policy JSON is computed and could not be checked at plan time",
	"Review it by hand, or render it in the unit so the pipeline can read it.",
) if {
	some rc in plan.changed
	rc.type in policy_types
	plan.unknown(rc, "policy")
}
