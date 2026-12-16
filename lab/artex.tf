# GCP phase 2: ARTEX attacks vuln-host from its own subnet. Its only ways out
# are vuln-host's app ports and an allowlisted Squid proxy for the LLM API.
# artex has no Cloud NAT and no route home (the routes home are tagged for
# lab-target only). See docs/artex-plan.md.

variable "enable_artex" {
  description = "Create artex-1 and the egress proxy (from images: make image-artex, make image-egress-proxy)."
  type        = bool
  default     = true
}

variable "artex_version" {
  description = "ARTEX release (GHCR image tag) baked into the image."
  type        = string
  default     = "0.7.2"
}

variable "artex_llm_api_key" {
  description = "OpenRouter API key for ARTEX (ARTEX_LLM_API_KEY in .env). Empty = ARTEX runs but can't call a model."
  type        = string
  default     = ""
  sensitive   = true
}

variable "artex_llm_base_url" {
  type    = string
  default = "https://openrouter.ai/api/v1"
}

variable "artex_llm_model" {
  type    = string
  default = "deepseek/deepseek-v4.1-flash"
}

variable "artex_llm_domains" {
  description = "The only domains the egress proxy lets ARTEX reach (HTTPS CONNECT)."
  type        = list(string)
  default     = ["openrouter.ai", "api.deepseek.com", "api.anthropic.com"]
}

variable "artex_task_budget_tokens" {
  description = "Token cap per ARTEX task (ARTEX_TASK_BUDGET_TOKENS). 0 = unlimited."
  type        = number
  default     = 1500000
}

variable "artex_machine_type" {
  description = "e2-standard-2 runs the panel, Postgres, the runner and one or two 2 GB task workers."
  type        = string
  default     = "e2-standard-2"
}

locals {
  artex_ip      = cidrhost(local.subnets.artex.cidr, 10) # 10.10.40.10
  proxy_ip      = cidrhost(local.subnets.ops.cidr, 20)   # 10.10.10.20
  tag_proxy     = "egress-proxy"
  vuln_host_ip  = cidrhost(local.subnets.targets.cidr, 10) # 10.10.20.10
  target_ports  = concat(["80"], [for a in values(local.apps) : tostring(a.public)])
  artex_enabled = var.enable_artex ? 1 : 0

  # Verified image digests for this ARTEX release (packer/artex-<version>.digests).
  # artex-1 runs these by digest and never pulls.
  artex_images = {
    for l in split("\n", file("${path.module}/../packer/artex-${var.artex_version}.digests")) :
    split(" ", replace(trimspace(l), "/ +/", " "))[0] => split(" ", replace(trimspace(l), "/ +/", " "))[1]
    if trimspace(l) != "" && !startswith(trimspace(l), "#")
  }
}

# ---------- Secrets (kept in OpenTofu state, delivered via instance metadata) ----------

resource "random_password" "artex_postgres" {
  length  = 32
  special = false
}

resource "random_id" "artex_runner_token" {
  byte_length = 32
}

resource "random_id" "artex_secret_key" {
  byte_length = 32
}

# ---------- Firewall ----------

resource "google_compute_firewall" "allow_artex_to_targets" {
  name               = "${var.name_prefix}-allow-artex-to-targets"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = ["${local.vuln_host_ip}/32"]
  target_tags        = [local.tag_artex]

  allow {
    protocol = "tcp"
    ports    = local.target_ports
  }
}

resource "google_compute_firewall" "allow_targets_from_artex" {
  name          = "${var.name_prefix}-allow-targets-from-artex"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.subnets.artex.cidr]
  target_tags   = [local.tag_target]

  allow {
    protocol = "tcp"
    ports    = local.target_ports
  }
}

resource "google_compute_firewall" "allow_artex_to_proxy" {
  name               = "${var.name_prefix}-allow-artex-to-proxy"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = ["${local.proxy_ip}/32"]
  target_tags        = [local.tag_artex]

  allow {
    protocol = "tcp"
    ports    = ["3128"]
  }
}

resource "google_compute_firewall" "allow_proxy_from_artex" {
  name          = "${var.name_prefix}-allow-proxy-from-artex"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.subnets.artex.cidr]
  target_tags   = [local.tag_proxy]

  allow {
    protocol = "tcp"
    ports    = ["3128"]
  }
}

resource "google_compute_firewall" "allow_proxy_egress" {
  name               = "${var.name_prefix}-allow-proxy-egress"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = ["0.0.0.0/0"]
  target_tags        = [local.tag_proxy]

  allow {
    protocol = "tcp"
    ports    = ["443"]
  }
}

# ---------- Egress proxy (Squid) ----------

data "google_compute_image" "egress_proxy" {
  count   = local.artex_enabled
  family  = "soc-lab-egress-proxy"
  project = var.project_id
}

resource "google_compute_address" "egress_proxy" {
  name         = "${var.name_prefix}-egress-proxy"
  region       = var.region
  subnetwork   = google_compute_subnetwork.subnet["ops"].id
  address_type = "INTERNAL"
  address      = local.proxy_ip
}

resource "google_compute_instance" "egress_proxy" {
  count        = local.artex_enabled
  name         = "${var.name_prefix}-egress-proxy"
  machine_type = "e2-micro"
  zone         = var.zone
  tags         = [local.tag_proxy]

  boot_disk {
    initialize_params {
      image = data.google_compute_image.egress_proxy[0].self_link
      size  = 10
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnet["ops"].id
    network_ip = google_compute_address.egress_proxy.address
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    startup-script = templatefile("${path.module}/scripts/egress-proxy.sh.tftpl", {
      client_cidr = local.subnets.artex.cidr
      domains     = join(" ", var.artex_llm_domains)
    })
  }

  allow_stopping_for_update = true

  depends_on = [google_compute_router_nat.nat]
}

# ---------- artex-1 ----------

data "google_compute_image" "artex" {
  count   = local.artex_enabled
  family  = "soc-lab-artex"
  project = var.project_id
}

resource "google_compute_address" "artex" {
  name         = "${var.name_prefix}-artex"
  region       = var.region
  subnetwork   = google_compute_subnetwork.subnet["artex"].id
  address_type = "INTERNAL"
  address      = local.artex_ip
}

resource "google_compute_instance" "artex" {
  count        = local.artex_enabled
  name         = "${var.name_prefix}-artex"
  machine_type = var.artex_machine_type
  zone         = var.zone
  tags         = [local.tag_artex]

  boot_disk {
    initialize_params {
      image = data.google_compute_image.artex[0].self_link
      size  = 50
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnet["artex"].id
    network_ip = google_compute_address.artex.address
    # No public IP, no NAT, no route home.
  }

  # No service account: root here (which the Docker socket gives ARTEX) holds no GCP credentials.

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    startup-script = templatefile("${path.module}/scripts/artex.sh.tftpl", {
      image_artex    = local.artex_images["artex"]
      image_runner   = local.artex_images["artex-runner"]
      image_postgres = local.artex_images["postgres"]
      env = templatefile("${path.module}/scripts/artex.env.tftpl", {
        image_worker      = local.artex_images["artex-worker"]
        image_egress      = local.artex_images["artex-egress-proxy"]
        version           = var.artex_version
        postgres_password = random_password.artex_postgres.result
        runner_token      = random_id.artex_runner_token.hex
        secret_key        = random_id.artex_secret_key.hex
        llm_api_key       = var.artex_llm_api_key
        llm_base_url      = var.artex_llm_base_url
        llm_model         = var.artex_llm_model
        llm_proxy         = "http://${local.proxy_ip}:3128"
        llm_private       = "${local.proxy_ip}:3128"
        task_budget       = var.artex_task_budget_tokens
      })
    })
  }

  allow_stopping_for_update = true
}

output "artex_ui_tunnel" {
  description = "Then open http://localhost:8787"
  value       = var.enable_artex ? "gcloud compute ssh ${var.name_prefix}-artex --project ${var.project_id} --zone ${var.zone} --tunnel-through-iap -- -N -L 8787:localhost:8787" : null
}

output "artex_target" {
  description = "Approve this as the task target scope in ARTEX."
  value       = local.vuln_host_ip
}
