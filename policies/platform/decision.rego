# The only entry point the pipeline queries: findings + enforcement level + exceptions -> deny / warn / exempted.
package platform.decision

import rego.v1

import data.platform.lib.exceptions

findings contains f if {
	some f in data.platform.rules.finding
}

# Consumer rules are additive and default to audit until the platform config raises them.
findings contains f if {
	some name
	some f in data.platform.custom[name].finding
	is_string(f.rule)
	is_string(f.msg)
}

pipeline_doc := p if {
	p := data.pipeline
} else := {}

policy := object.get(pipeline_doc, "policy", {})

level(f) := l if {
	l := policy.by_tier[f.tier][f.rule]
} else := l if {
	l := policy.rules[f.rule]
} else := object.get(policy, "default", "audit")

deny contains f if {
	some f in findings
	level(f) == "enforce"
	not exceptions.exempt(f)
}

warn contains f if {
	some f in findings
	level(f) == "audit"
	not exceptions.exempt(f)
}

warn contains w if some w in exceptions.expiring_soon

warn contains w if some w in exceptions.invalid

exempted contains f if {
	some f in findings
	level(f) != "off"
	exceptions.exempt(f)
}

result := {
	"deny": [f | some f in deny],
	"warn": [f | some f in warn],
	"exempted": [f | some f in exempted],
}
