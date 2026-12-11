# Checks on the rendered unit config (source, dependencies, tags); secrets are stripped before this sees it.
package platform.rules

import rego.v1

import data.platform.lib.mk

unit_config := object.get(object.get(input, "unit", {}), "config", {})

pipeline := pipeline_doc

module_source := s if {
	s := object.get(unit_config, "source", "")
	is_string(s)
	s != ""
}

source_ref(s) := ref if {
	parts := regex.find_all_string_submatch_n(`[?&]ref=([^&]+)`, s, 1)
	count(parts) > 0
	ref := parts[0][1]
}

pinned(s) if regex.match(`^v?[0-9]+(\.[0-9]+)*$`, source_ref(s))

pinned(s) if regex.match(`^[0-9a-f]{40}$`, source_ref(s))

# Registry sources pin with an exact ?version=, not a ref.
pinned(s) if regex.match(`[?&]version=v?[0-9]+(\.[0-9]+)*($|&)`, s)

remote(s) if regex.match(`^(git|git::|git@|https?://|tfr://|registry\.)`, s)

# UC001: a branch ref means the environment runs whatever main is at plan time.
finding contains mk.new("UC001", "medium", "", sprintf(
	"%s uses module source %s without a version tag. Pin ?ref=vYYYY.MM.DD (or a commit SHA) so a module change reaches this environment only by a reviewed bump.",
	[mk.unit_path, module_source],
)) if {
	remote(module_source)
	not pinned(module_source)
}

# UC002: modules must come from the reviewed module repositories.
finding contains mk.new("UC002", "high", "", sprintf(
	"%s sources its module from %s, which is not an approved module location. Approved prefixes: %s.",
	[mk.unit_path, module_source, concat(", ", allowed)],
)) if {
	allowed := object.get(pipeline, "allowed_module_sources", [])
	count(allowed) > 0
	not startswith_any(module_source, allowed)
}

startswith_any(s, prefixes) if {
	some p in prefixes
	startswith(s, p)
}

# UC003: same as PF008 but on the evaluated config, which also catches values built in locals.
finding contains mk.new("UC003", "high", "", sprintf(
	"%s: dependency %q allows mock outputs on apply. Remove \"apply\" from mock_outputs_allowed_terraform_commands.",
	[mk.unit_path, d.name],
)) if {
	some d in object.get(unit_config, "dependencies", [])
	"apply" in object.get(d, "mock_allowed", [])
}

# UC004: the unit-level tags that tie spend and tickets to a change.
finding contains mk.new("UC004", "low", "", sprintf(
	"%s: inputs.tags has no %q. Add it to additional_tags in the unit.",
	[mk.unit_path, t],
)) if {
	tags := object.get(unit_config, "tags", null)
	is_object(tags)
	some t in object.get(pipeline, "required_unit_tags", [])
	not lower(t) in {lower(k) | some k, _ in tags}
}
