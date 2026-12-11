# Destructive changes: data-bearing resources are never deleted or replaced as a side effect of a normal change.
package platform.rules

import rego.v1

import data.platform.lib.mk
import data.platform.lib.plan

destroy_run if object.get(object.get(input, "context", {}), "destroy", false) == true

stateful := {t | some t in object.get(pipeline_doc, "stateful_types", [])}

finding contains mk.for_resource(
	"DST001", "critical", rc, verb,
	"This resource holds data or identity. If it is intended, run the destroy dispatch or add a dated exception naming this address; otherwise fix the attribute forcing replacement (see replace_paths in the plan).",
) if {
	not destroy_run
	some rc in plan.removing
	rc.type in stateful
	verb := replace_or_delete(rc)
}

replace_or_delete(rc) := "will be REPLACED (destroyed and recreated)" if plan.is_replace(rc)

replace_or_delete(rc) := "will be DELETED" if not plan.is_replace(rc)

delete_count := count(plan.removing)

max_deletes := object.get(object.get(pipeline_doc, "limits", {}), "max_deletes_per_unit", 10)

finding contains mk.new("DST002", "high", "", sprintf(
	"%s: plan removes %d resources (limit %d). Large deletions usually mean a moved unit, a changed for_each key or a module ref jump; check for a state move before applying.",
	[mk.unit_path, delete_count, max_deletes],
)) if {
	not destroy_run
	delete_count > max_deletes
}
