# Bakes the egress proxy: Ubuntu with Squid installed. The allowlist itself is
# written at boot from lab/artex.tf. Run via `make image-egress-proxy`.
packer {
  required_plugins {
    googlecompute = {
      version = ">= 1.1.0"
      source  = "github.com/hashicorp/googlecompute"
    }
  }
}

variable "project_id" { type = string }
variable "zone" {
  type    = string
  default = "us-central1-a"
}

locals {
  stamp = formatdate("YYYYMMDD-hhmmss", timestamp())
}

source "googlecompute" "egress_proxy" {
  project_id   = var.project_id
  zone         = var.zone
  machine_type = "e2-small"
  disk_size    = 10
  disk_type    = "pd-standard"

  source_image_family     = "ubuntu-2404-lts-amd64"
  source_image_project_id = ["ubuntu-os-cloud"]

  network          = "soc-lab-vpc"
  subnetwork       = "soc-lab-ops"
  tags             = ["packer-build"]
  use_iap          = true
  use_internal_ip  = true
  omit_external_ip = true
  ssh_username     = "packer"
  metadata = {
    enable-oslogin = "FALSE"
  }

  image_name        = "soc-lab-egress-proxy-${local.stamp}"
  image_family      = "soc-lab-egress-proxy"
  image_description = "Squid egress proxy for ARTEX (allowlist written at boot)"
  image_labels      = { env = "lab", role = "egress-proxy" }
}

build {
  sources = ["source.googlecompute.egress_proxy"]

  provisioner "shell" {
    inline = [
      "sudo apt-get -o DPkg::Lock::Timeout=180 update -y",
      "sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=180 install -y squid",
      "sudo systemctl stop squid",
      "squid -v | head -1 | sudo tee /opt/SQUID_VERSION",
      "sudo rm -f /etc/ssh/ssh_host_*",
      "sudo apt-get clean",
    ]
  }
}
