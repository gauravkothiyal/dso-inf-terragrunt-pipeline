# Fixture builders shared by the rule tests.
package platform.rules_test

import rego.v1

cfg := {
	"policy": {"default": "audit", "rules": {"IAM001": "enforce", "DST001": "enforce"}, "by_tier": {"protected": {"UC001": "enforce"}}},
	"required_tags": ["Environment"],
	"required_unit_tags": ["JiraTask", "Service"],
	"allowed_regions": ["us-east-1", "us-east-2"],
	"allowed_module_sources": ["git@github.veritextcorp.com:Veritext/"],
	"stateful_types": ["aws_db_instance", "aws_s3_bucket"],
	"limits": {"max_deletes_per_unit": 2},
	"allowed_terraform": ["1.15.8"],
}

unit(tier) := {"path": "aws/veritext/us-east-2/stg/partner-best-match/api", "tier": tier}

rc(address, type, actions, after) := {
	"address": address, "type": type, "name": split(address, ".")[count(split(address, ".")) - 1],
	"mode": "managed", "change": {"actions": actions, "after": after},
}

plan_input(changes) := {"unit": unit("selfserve"), "plan": {"resource_changes": changes, "terraform_version": "1.15.8"}}

ids(findings) := {f.rule | some f in findings}

findings_for(inp) := r if {
	r := data.platform.rules.finding with input as inp with data.pipeline as cfg
}

fires(inp, rule) if rule in ids(findings_for(inp))

quiet(inp, rule) if not rule in ids(findings_for(inp))
