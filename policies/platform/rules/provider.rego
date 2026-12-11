# Provider and toolchain guards read from the plan's configuration block.
package platform.rules

import rego.v1

import data.platform.lib.mk

plan_doc := object.get(input, "plan", {})

provider_configs := object.get(object.get(plan_doc, "configuration", {}), "provider_config", {})

pipeline_cfg := pipeline_doc

finding contains mk.new("PRV001", "critical", name, sprintf(
	"%s: provider %s sets %s as a literal. Remove it; credentials come from the pipeline role.",
	[mk.unit_path, name, attr],
)) if {
	some name, p in provider_configs
	some attr in ["access_key", "secret_key", "token"]
	is_string(p.expressions[attr].constant_value)
}

finding contains mk.new("PRV002", "high", name, sprintf(
	"%s: provider %s targets region %s, which is not in the allowed list %v.",
	[mk.unit_path, name, region, allowed],
)) if {
	allowed := object.get(pipeline_cfg, "allowed_regions", [])
	count(allowed) > 0
	some name, p in provider_configs
	startswith(object.get(p, "name", ""), "aws")
	region := p.expressions.region.constant_value
	not region in allowed
}

finding contains mk.new("TF001", "critical", "", sprintf(
	"%s was planned with terraform %s; shared state allows only %v. A newer CLI rewrites terraform_version in state and that cannot be undone.",
	[mk.unit_path, v, allowed],
)) if {
	allowed := object.get(pipeline_cfg, "allowed_terraform", [])
	count(allowed) > 0
	v := object.get(plan_doc, "terraform_version", "")
	v != ""
	not v in allowed
}
