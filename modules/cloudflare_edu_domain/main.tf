# A school-friendly address in front of Cloud Run, off unless envs/edu names one.
#
# Why a Worker and not a DNS record: Cloud Run answers only to its own host name,
# me-west1 has no domain mappings, and rewriting the Host header in a Cloudflare
# rule is an Enterprise feature. A load balancer would do it inside Google, from
# about $20 a month.
#
# The price of this one is privacy, not money: Cloudflare opens the connection, so
# students' answers pass through it in the clear, possibly outside Israel. Get the
# school's yes, and Cloudflare onto the list of processors, before turning it on.

resource "cloudflare_workers_script" "proxy" {
  account_id         = var.account_id
  script_name        = "edu-proxy"
  main_module        = "worker.js"
  content            = file("${path.module}/worker.js")
  compatibility_date = "2026-12-01"

  # No request logs at Cloudflare: they would be a second copy, outside the 30 days.
  observability = {
    enabled = false
  }

  bindings = [{
    name = "ORIGIN_HOST"
    type = "plain_text"
    text = var.origin_host
  }]
}

resource "cloudflare_workers_custom_domain" "this" {
  account_id = var.account_id
  zone_id    = var.zone_id
  hostname   = var.hostname
  service    = cloudflare_workers_script.proxy.script_name
}
