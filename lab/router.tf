variable "ts_authkey" {
  description = "Tailscale auth key, pre-tagged with var.ts_tag. Only used when the router boots from plain Ubuntu (use_ts_router_image = false); the Packer image is already logged in. From TS_AUTHKEY in .env."
  type        = string
  default     = ""
  sensitive   = true
}

variable "use_ts_router_image" {
  description = "Boot the router from the newest image in family soc-lab-ts-router (make image-ts-router), which carries its tailnet identity. False = plain Ubuntu joining with ts_authkey."
  type        = bool
  default     = true
}

data "google_compute_image" "ts_router" {
  count   = var.use_ts_router_image ? 1 : 0
  family  = "soc-lab-ts-router"
  project = var.project_id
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

# Tailscale subnet router, built from an image carrying its tailnet identity
# (make image-ts-router), so teardown and rebuild keep the same node. e2-micro with a 30 GB
# pd-standard disk in us-central1 fits GCP's always-free tier.
resource "google_compute_instance" "ts_router" {
  name           = "${var.name_prefix}-ts-router"
  machine_type   = "e2-micro"
  zone           = var.zone
  can_ip_forward = true # forwards targets <-> tailnet traffic
  tags           = [local.tag_router]

  boot_disk {
    initialize_params {
      image = var.use_ts_router_image ? data.google_compute_image.ts_router[0].self_link : data.google_compute_image.ubuntu.self_link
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
    # A metadata key, not metadata_startup_script, so script edits update the
    # VM in place instead of replacing it.
    startup-script = templatefile("${path.module}/scripts/tailscale-router.sh.tftpl", {
      ts_authkey       = var.ts_authkey
      ts_tag           = var.ts_tag
      advertise_routes = local.subnets.targets.cidr
      hostname         = "${var.name_prefix}-ts-router"
    })
  }

  allow_stopping_for_update = true

  depends_on = [google_compute_router_nat.nat]
}

output "ts_router_internal_ip" {
  value = google_compute_instance.ts_router.network_interface[0].network_ip
}
