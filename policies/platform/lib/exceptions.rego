# Exceptions are dated, owned and narrow; an incomplete or expired entry does not apply.
package platform.lib.exceptions

import rego.v1

entries := e if {
	e := data.exceptions
} else := []

now_ns := time.now_ns()

exempt(f) if {
	some e in entries
	matches(e, f)
	valid(e)
}

matches(e, f) if {
	e.rule == f.rule
	glob.match(e.unit, ["/"], f.unit)
	address_matches(e, f)
}

address_matches(e, _) if object.get(e, "address", "") == ""

address_matches(e, f) if {
	e.address != ""
	e.address == f.address
}

address_matches(e, f) if {
	endswith(e.address, "*")
	startswith(f.address, trim_suffix(e.address, "*"))
}

valid(e) if {
	object.get(e, "reason", "") != ""
	object.get(e, "approved_by", "") != ""
	object.get(e, "ticket", "") != ""
	not expired(e)
}

expiry_ns(e) := time.parse_rfc3339_ns(concat("", [e.expires, "T23:59:59Z"]))

expired(e) if now_ns > expiry_ns(e)

# A malformed or missing date must not become a permanent exemption.
expired(e) if not expiry_ns(e)

expiring_soon contains w if {
	some e in entries
	valid(e)
	days := floor((expiry_ns(e) - now_ns) / 86400000000000)
	days < 30
	w := {
		"rule": "EXC001", "severity": "info", "unit": e.unit, "tier": "", "address": object.get(e, "address", ""),
		"msg": sprintf("exception for %s on %s expires in %d day(s) (%s, %s). Renew it or fix the resource.", [e.rule, e.unit, days, e.expires, e.ticket]),
	}
}

invalid contains w if {
	some e in entries
	not valid(e)
	not expired(e)
	w := {
		"rule": "EXC002", "severity": "info", "unit": object.get(e, "unit", ""), "tier": "", "address": "",
		"msg": sprintf("exception for %v is ignored: it needs reason, approved_by, ticket and expires", [object.get(e, "rule", "?")]),
	}
}
