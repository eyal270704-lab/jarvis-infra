package main

import rego.v1

server(actions) := {"resource_changes": [{
	"address": "module.vps.hcloud_server.this",
	"type": "hcloud_server",
	"change": {"actions": actions},
}]}

test_rescale_in_place_passes if {
	count(deny) == 0 with input as server(["update"])
}

test_no_change_passes if {
	count(deny) == 0 with input as server(["no-op"])
}

test_replace_fails if {
	some msg in deny with input as server(["delete", "create"])
	contains(msg, "wa-auth")
}

test_create_then_delete_fails if {
	count(deny) > 0 with input as server(["create", "delete"])
}

test_destroy_fails if {
	count(deny) > 0 with input as server(["delete"])
}

test_replace_allowed_on_manual_run if {
	count(deny) == 0 with input as server(["delete", "create"]) with data.allow_server_replace as true
}

test_other_resource_delete_passes if {
	count(deny) == 0 with input as {"resource_changes": [{"address": "module.vps.hcloud_firewall.deny_inbound", "type": "hcloud_firewall", "change": {"actions": ["delete", "create"]}}]}
}

test_renamed_server_replace_fails if {
	count(deny) > 0 with input as {"resource_changes": [{"address": "module.vps.hcloud_server.renamed[0]", "type": "hcloud_server", "change": {"actions": ["delete", "create"]}}]}
}
