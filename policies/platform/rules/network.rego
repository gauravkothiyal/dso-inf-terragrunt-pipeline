# Internet ingress to ports that should never face the internet; load balancers on 80/443 stay allowed.
package platform.rules

import rego.v1

import data.platform.lib.mk
import data.platform.lib.plan

never_public := {
	22: "SSH", 23: "Telnet", 135: "RPC", 445: "SMB", 1433: "MSSQL", 1521: "Oracle", 2049: "NFS",
	3306: "MySQL", 3389: "RDP", 5432: "PostgreSQL", 5984: "CouchDB", 6379: "Redis",
	9200: "Elasticsearch", 11211: "Memcached", 27017: "MongoDB",
}

world_v4 := "0.0.0.0/0"

world_v6 := "::/0"

open_to_world(rule) if world_v4 in object.get(rule, "cidr_blocks", [])

open_to_world(rule) if world_v6 in object.get(rule, "ipv6_cidr_blocks", [])

covers(rule, _) if object.get(rule, "protocol", "") in {"-1", "all"}

covers(rule, port) if {
	rule.from_port <= port
	rule.to_port >= port
}

finding contains mk.for_resource(
	"NET001", "critical", rc, sprintf("ingress opens %s (%d) to the internet", [name, port]),
	"Use SSM Session Manager, a VPN or a bastion; for a load balancer, allow its security group, not a CIDR.",
) if {
	some rc in plan.resources("aws_security_group")
	some rule in object.get(plan.values(rc), "ingress", [])
	open_to_world(rule)
	some port, name in never_public
	covers(rule, port)
}

finding contains mk.for_resource(
	"NET001", "critical", rc, sprintf("opens %s (%d) to the internet", [name, port]),
	"Use SSM Session Manager, a VPN or a bastion.",
) if {
	some rc in plan.resources("aws_security_group_rule")
	v := plan.values(rc)
	v.type == "ingress"
	open_to_world(v)
	some port, name in never_public
	covers(v, port)
}

finding contains mk.for_resource(
	"NET001", "critical", rc, sprintf("opens %s (%d) to the internet", [name, port]),
	"Use SSM Session Manager, a VPN or a bastion.",
) if {
	some rc in plan.resources("aws_vpc_security_group_ingress_rule")
	v := plan.values(rc)
	object.get(v, "cidr_ipv4", "") == world_v4
	some port, name in never_public
	covers(v, port)
}

finding contains mk.for_resource(
	"NET001", "critical", rc, sprintf("opens %s (%d) to the internet over IPv6", [name, port]),
	"Use SSM Session Manager, a VPN or a bastion.",
) if {
	some rc in plan.resources("aws_vpc_security_group_ingress_rule")
	v := plan.values(rc)
	object.get(v, "cidr_ipv6", "") == world_v6
	some port, name in never_public
	covers(v, port)
}

finding contains mk.for_resource(
	"NET002", "critical", rc, "ingress allows all protocols and ports from the internet",
	"Name the ports the workload serves.",
) if {
	some rc in plan.resources("aws_security_group")
	some rule in object.get(plan.values(rc), "ingress", [])
	open_to_world(rule)
	object.get(rule, "protocol", "") == "-1"
}
