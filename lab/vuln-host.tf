variable "wazuh_manager_address" {
  description = "Homelab Wazuh manager's LAN address. GCP reaches it through the home Tailscale gateway, which must advertise it as a /32 route."
  type        = string

  validation {
    condition     = can(cidrhost("${var.wazuh_manager_address}/32", 0))
    error_message = "wazuh_manager_address must be an IPv4 address, e.g. 192.168.1.155."
  }
}

variable "wazuh_version" {
  description = "Homelab manager's exact Wazuh version, e.g. 4.14.8. The agent is pinned to it: a manager rejects agents newer than itself."
  type        = string

  validation {
    condition     = can(regex("^\\d+\\.\\d+\\.\\d+$", var.wazuh_version))
    error_message = "wazuh_version must be the manager's exact version, e.g. 4.14.8."
  }
}

variable "wazuh_agent_group" {
  description = "Wazuh agent group to enroll into. It must already exist on the manager, or enrollment fails. Empty = default group."
  type        = string
  default     = ""
}

variable "wazuh_registration_password" {
  description = "Agent enrollment password, if the manager requires one (WAZUH_REGISTRATION_PASSWORD in .env)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "vuln_host_machine_type" {
  description = "8 GB fits Juice Shop, DVWA, VAmPI and crAPI together."
  type        = string
  default     = "e2-standard-2"
}

variable "enable_crapi" {
  description = "Run OWASP crAPI (about 10 containers, ~3 GB RAM)."
  type        = bool
  default     = true
}

variable "crapi_ref" {
  description = "Git ref of github.com/OWASP/crAPI to deploy, as heads/<branch> or tags/<tag>."
  type        = string
  default     = "heads/main"
}

variable "targets_setup_egress" {
  description = "Let targets reach the internet on 80/443. Only needed when vuln-host boots from plain Ubuntu (use_vuln_host_image = false); the Packer image already has everything."
  type        = bool
  default     = false
}

variable "use_vuln_host_image" {
  description = "Boot vuln-host from the newest Packer image in family soc-lab-vuln-host (make image-vuln-host). False = plain Ubuntu, installed at first boot (~15 min, needs targets_setup_egress)."
  type        = bool
  default     = true
}

# Newest baked image. Building a new one and applying replaces vuln-host with
# a clean copy; the baked Wazuh key keeps it the same agent.
data "google_compute_image" "vuln_host" {
  count   = var.use_vuln_host_image ? 1 : 0
  family  = "soc-lab-vuln-host"
  project = var.project_id
}

locals {
  # public = port nginx listens on (what you and ARTEX hit);
  # upstream = where the container listens, on 127.0.0.1 only.
  # Every request passes nginx, so every app gets an access log Wazuh reads.
  apps = merge({
    juice-shop = { public = 3000, upstream = 13000, image = "bkimminich/juice-shop:latest", port = 3000, env = {} }
    dvwa       = { public = 8081, upstream = 18081, image = "vulnerables/web-dvwa:latest", port = 80, env = {} }
    vampi      = { public = 5000, upstream = 15000, image = "erev0s/vampi:latest", port = 5000, env = { vulnerable = "1" } }
    }, var.enable_crapi ? {
    # crAPI runs from its own compose file and binds 127.0.0.1:8888 and :8025 itself.
    crapi      = { public = 8880, upstream = 8888, image = "", port = 0, env = {} }
    crapi-mail = { public = 8026, upstream = 8025, image = "", port = 0, env = {} }
  } : {})

  compose = yamlencode({
    name = "vuln-lab"
    services = { for name, a in local.apps : name => {
      image       = a.image
      restart     = "unless-stopped"
      ports       = ["127.0.0.1:${a.upstream}:${a.port}"]
      environment = a.env
    } if a.image != "" }
  })

  nginx_conf = templatefile("${path.module}/scripts/nginx-vuln-lab.conf.tftpl", { apps = local.apps })
}

# Fixed address, so app URLs and ARTEX's target scope survive rebuilds.
resource "google_compute_address" "vuln_host" {
  name         = "${var.name_prefix}-vuln-host"
  region       = var.region
  subnetwork   = google_compute_subnetwork.subnet["targets"].id
  address_type = "INTERNAL"
  address      = cidrhost(local.subnets.targets.cidr, 10)
}

resource "google_compute_instance" "vuln_host" {
  name         = "${var.name_prefix}-vuln-host"
  machine_type = var.vuln_host_machine_type
  zone         = var.zone
  tags         = [local.tag_target]

  boot_disk {
    initialize_params {
      image = var.use_vuln_host_image ? data.google_compute_image.vuln_host[0].self_link : data.google_compute_image.ubuntu.self_link
      size  = 40
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnet["targets"].id
    network_ip = google_compute_address.vuln_host.address
    # No public IP. Reachable only over the tailnet (and IAP for SSH).
  }

  # No service account: an SSRF that reaches the metadata server finds no token.

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    # As a metadata key (not metadata_startup_script) so a script change
    # updates the VM in place instead of replacing it. It runs on next boot.
    startup-script = local.vuln_host_script
  }

  allow_stopping_for_update = true

  depends_on = [google_compute_router_nat.nat]
}

locals {
  vuln_host_script = templatefile("${path.module}/scripts/vuln-host.sh.tftpl", {
    compose               = local.compose
    nginx_conf            = local.nginx_conf
    enable_crapi          = var.enable_crapi
    crapi_ref             = var.crapi_ref
    manager               = var.wazuh_manager_address
    wazuh_version         = var.wazuh_version
    agent_group           = var.wazuh_agent_group
    registration_password = var.wazuh_registration_password
  })
}

output "vuln_host_internal_ip" {
  value = google_compute_instance.vuln_host.network_interface[0].network_ip
}

output "app_urls" {
  description = "Open over the tailnet."
  value = { for name, a in local.apps : name =>
    "http://${google_compute_instance.vuln_host.network_interface[0].network_ip}:${a.public}"
  }
}

# Packer runs this same script to bake the image (make image-vuln-host).
output "vuln_host_script" {
  value     = local.vuln_host_script
  sensitive = true
}
