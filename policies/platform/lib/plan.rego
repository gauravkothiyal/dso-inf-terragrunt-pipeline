# Plan selection helpers; every rule goes through these so "matches nothing" bugs live in one place.
package platform.lib.plan

import rego.v1

resource_changes := object.get(object.get(input, "plan", {}), "resource_changes", [])

# Managed resources being created or updated; .after is judged, deletes are never policed for config.
changed contains rc if {
	some rc in resource_changes
	object.get(rc, "mode", "managed") != "data"
	rc.change.actions != ["no-op"]
	rc.change.actions != ["delete"]
	rc.change.actions != ["read"]
}

resources(type) := {rc | some rc in changed; rc.type == type}

values(rc) := object.get(rc.change, "after", {})

unknown(rc, key) if object.get(object.get(rc.change, "after_unknown", {}), key, false) == true

# Deletes and replacements, for the destructive-change rules.
removing contains rc if {
	some rc in resource_changes
	object.get(rc, "mode", "managed") != "data"
	"delete" in rc.change.actions
}

is_replace(rc) if {
	"delete" in rc.change.actions
	"create" in rc.change.actions
}

# tags_all carries provider default_tags too; fall back to tags.
tags(rc) := t if {
	t := object.get(values(rc), "tags_all", null)
	is_object(t)
} else := t if {
	t := object.get(values(rc), "tags", null)
	is_object(t)
} else := {}

# Same module path and resource name: how a bucket and its companion resources pair up inside modules.
same_resource(a, b) if {
	object.get(a, "module_address", "") == object.get(b, "module_address", "")
	a.name == b.name
}

as_array(x) := x if is_array(x)

as_array(x) := [x] if not is_array(x)
