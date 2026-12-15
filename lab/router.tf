variable "ts_authkey" {
  description = "Tailscale auth key for the router: reusable, pre-tagged with var.ts_tag. Comes from TS_AUTHKEY in .env via the Makefile; never commit it."
  type        = string
  sensitive   = true
}

variable "ts_tag" {
  description = "Tailscale tag the router joins with. Must match the auth key's tag and the ACL in docs/tailscale-acl.md."
  type        = string
  default     = "tag:soc-gcp"
}

data "google_compute_image" "ubuntu" {
  family  = "ubuntu-2404-lts-amd64"
  project = "ubuntu-os-cloud"
}

# Tailscale subnet router: the only VM that's always on. e2-micro with a 30 GB
# pd-standard disk in us-central1 fits GCP's always-free tier.
resource "google_compute_instance" "ts_router" {
  name           = "${var.name_prefix}-ts-router"
  machine_type   = "e2-micro"
  zone           = var.zone
  can_ip_forward = true # forwards targets <-> tailnet traffic
  tags           = [local.tag_router]

  boot_disk {
    initialize_params {
      image = data.google_compute_image.ubuntu.self_link
      size  = 30
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnet["ops"].id
    # No public IP. Egress via Cloud NAT.
  }

  # No service_account block: no GCP credentials on the VM.

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
  }

  metadata_startup_script = templatefile("${path.module}/scripts/tailscale-router.sh.tftpl", {
    ts_authkey       = var.ts_authkey
    ts_tag           = var.ts_tag
    advertise_routes = local.subnets.targets.cidr
    hostname         = "${var.name_prefix}-ts-router"
  })

  allow_stopping_for_update = true

  depends_on = [google_compute_router_nat.nat]
}

output "ts_router_internal_ip" {
  value = google_compute_instance.ts_router.network_interface[0].network_ip
}
