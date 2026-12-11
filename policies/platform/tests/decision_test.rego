# Enforcement levels, tier overrides, exceptions and consumer rules, end to end through the decision.
package platform.rules_test

import rego.v1

admin := rc("aws_iam_policy.p", "aws_iam_policy", ["create"], {"tags_all": {"Environment": "stg"}, "policy": json.marshal({"Statement": [{"Effect": "Allow", "Action": "*", "Resource": "*"}]})})

decide(inp, exc) := r if {
	r := data.platform.decision.result with input as inp with data.pipeline as cfg with data.exceptions as exc
}

rules_in(list) := {f.rule | some f in list}

test_enforced_rule_denies if "IAM001" in rules_in(decide(plan_input([admin]), []).deny)

s3_star := rc("aws_iam_policy.s", "aws_iam_policy", ["create"], {"tags_all": {"Environment": "stg"}, "policy": json.marshal({"Statement": [{"Effect": "Allow", "Action": "s3:*", "Resource": "*"}]})})

test_audit_rule_warns_not_denies if {
	r := decide(plan_input([s3_star]), [])
	"IAM002" in rules_in(r.warn)
	not "IAM002" in rules_in(r.deny)
}

ref_main := {"source": "git@github.veritextcorp.com:Veritext/m.git//AWS/x?ref=main"}

test_tier_override_enforces_in_protected if "UC001" in rules_in(decide({"unit": object.union(unit("protected"), {"config": ref_main})}, []).deny)

test_tier_override_only_audits_selfserve if "UC001" in rules_in(decide({"unit": object.union(unit("selfserve"), {"config": ref_main})}, []).warn)

valid_exc := {
	"rule": "IAM001", "unit": "aws/veritext/us-east-2/stg/**", "address": "aws_iam_policy.p",
	"reason": "break-glass role for incident tooling", "approved_by": "@Veritext/DevOps", "ticket": "DEVOPS-1", "expires": "2099-01-01",
}

test_valid_exception_exempts if {
	r := decide(plan_input([admin]), [valid_exc])
	not "IAM001" in rules_in(r.deny)
	"IAM001" in rules_in(r.exempted)
}

test_expired_exception_does_not_apply if "IAM001" in rules_in(decide(plan_input([admin]), [object.union(valid_exc, {"expires": "2020-01-01"})]).deny)

test_exception_without_ticket_does_not_apply if {
	r := decide(plan_input([admin]), [object.remove(valid_exc, ["ticket"])])
	"IAM001" in rules_in(r.deny)
	"EXC002" in rules_in(r.warn)
}

test_malformed_date_does_not_apply if "IAM001" in rules_in(decide(plan_input([admin]), [object.union(valid_exc, {"expires": "someday"})]).deny)

test_exception_for_other_unit_does_not_apply if "IAM001" in rules_in(decide(plan_input([admin]), [object.union(valid_exc, {"unit": "aws/veritext/us-east-1/**"})]).deny)

test_expiring_soon_warns if {
	soon := time.format([time.now_ns() + (((10 * 24) * 3600) * 1000000000), "UTC", "2006-01-02"])
	"EXC001" in rules_in(decide(plan_input([admin]), [object.union(valid_exc, {"expires": soon})]).warn)
}

test_off_rule_is_silent if {
	r := data.platform.decision.result with input as plan_input([admin]) with data.pipeline as object.union(object.remove(cfg, ["policy"]), {"policy": {"default": "off", "rules": {}, "by_tier": {}}}) with data.exceptions as []
	count(r.deny) == 0
	count(r.warn) == 0
}

test_custom_rule_is_collected_as_audit if {
	custom := {{"rule": "CUSTOM001", "severity": "low", "unit": "u", "tier": "", "address": "", "msg": "team rule"}}
	r := data.platform.decision.result with input as {"unit": unit("selfserve")} with data.pipeline as cfg with data.exceptions as [] with data.platform.custom.team.finding as custom
	"CUSTOM001" in rules_in(r.warn)
}
