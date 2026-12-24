# A private network for one purpose: Cloud Run to the database.
#
# Cloud Run sends all its outbound traffic here (run.tf), and there is no NAT and
# no Private Google Access. So the containers can reach the database and nothing
# else: a bug or a bad dependency has nowhere to send student data. An app
# version that must call out (a language model, say) needs a NAT here first,
# which makes that a visible, reviewed change.

resource "google_compute_network" "this" {
  name                    = "edu"
  auto_create_subnetworks = false
}

# /26 is the smallest that Cloud Run accepts. It takes two addresses per instance
# and one per job run, and holds them for some minutes afterwards.
resource "google_compute_subnetwork" "run" {
  name                     = "edu-run"
  region                   = var.region
  network                  = google_compute_network.this.id
  ip_cidr_range            = "10.20.0.0/26"
  private_ip_google_access = false
}

# Cloud SQL lives in a network of Google's that is peered with this one.
resource "google_compute_global_address" "sql" {
  name          = "edu-sql"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = "10.20.16.0"
  prefix_length = 24
  network       = google_compute_network.this.id
}

resource "google_service_networking_connection" "sql" {
  network                 = google_compute_network.this.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.sql.name]
}
