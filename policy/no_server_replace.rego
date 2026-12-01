# Guard for the VPS's stateful volumes (wa-auth, claude-home).
#
# A delete (or replace) of the server loses both: a WhatsApp relink plus a Claude
# login. The in-place rescale to cx33 is an update, so it passes. A delete is
# allowed only when the apply run is a workflow_dispatch with replace_server,
# which the workflow reports as data.allow_server_replace = true. PR plans never
# set it, so a PR whose plan deletes the server fails.
package main

import rego.v1

server_address := "module.vps.hcloud_server.this"

# Match by type too, so a move, index or rename of the server can't slip past.
is_server(rc) if rc.address == server_address

is_server(rc) if rc.type == "hcloud_server"

default allow_server_replace := false

allow_server_replace := data.allow_server_replace == true

deny contains msg if {
	some rc in object.get(input, "resource_changes", [])
	is_server(rc)
	"delete" in rc.change.actions
	not allow_server_replace
	msg := sprintf("%s: the plan deletes or replaces the server, which loses wa-auth and claude-home (WhatsApp relink + Claude login). Run the terraform workflow by hand with replace_server if you mean it.", [rc.address])
}
