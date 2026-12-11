# Builds findings in the one shape the decision, exceptions and reports understand.
package platform.lib.mk

import rego.v1

unit_path := object.get(object.get(input, "unit", {}), "path", "")

tier := object.get(object.get(input, "unit", {}), "tier", "")

new(rule, severity, address, msg) := {
	"rule": rule,
	"severity": severity,
	"unit": unit_path,
	"tier": tier,
	"address": address,
	"msg": msg,
}

# For repository-level findings, which have no unit in input.
at(rule, severity, unit, address, msg) := {
	"rule": rule,
	"severity": severity,
	"unit": unit,
	"tier": "",
	"address": address,
	"msg": msg,
}

for_resource(rule, severity, rc, problem, remedy) := new(
	rule, severity, rc.address,
	sprintf("%s (%s): %s. %s", [rc.address, rc.type, problem, remedy]),
)
