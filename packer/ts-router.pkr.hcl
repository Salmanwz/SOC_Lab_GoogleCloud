# Bakes the Tailscale router with its node identity (tailscaled.state, saved
# from the running router by `make state-ts-router`). A router built from this
# image is the same tailnet node: same name, same 100.x address, routes and
# tags already set, no auth key needed. Run via `make image-ts-router`.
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

source "googlecompute" "ts_router" {
  project_id   = var.project_id
  zone         = var.zone
  machine_type = "e2-small" # build only; the router itself runs on e2-micro
  disk_size    = 30         # free-tier pd-standard limit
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

  image_name        = "soc-lab-ts-router-${local.stamp}"
  image_family      = "soc-lab-ts-router"
  image_description = "Tailscale subnet router with baked node identity"
  image_labels      = { env = "lab", role = "ts-router" }
}

build {
  sources = ["source.googlecompute.ts_router"]

  provisioner "file" {
    source      = "secrets/ts-router.state"
    destination = "/tmp/tailscaled.state"
  }

  provisioner "shell" {
    inline = [
      "curl -fsSL https://tailscale.com/install.sh | sudo sh",
      # The installer starts tailscaled with an empty state. Stop it before the
      # baked state goes in, and never start it here: the live router holds the
      # same identity, and two copies online at once would fight over it.
      "sudo systemctl stop tailscaled",
      "sudo install -m 600 -o root -g root /tmp/tailscaled.state /var/lib/tailscale/tailscaled.state",
      "sudo rm -f /tmp/tailscaled.state",
      "sudo systemctl enable tailscaled",
      "printf 'net.ipv4.ip_forward = 1\\nnet.ipv6.conf.all.forwarding = 1\\n' | sudo tee /etc/sysctl.d/99-tailscale.conf",
      "tailscale version | head -1 | sudo tee /opt/TS_VERSION",
      "sudo rm -f /etc/ssh/ssh_host_*",
      "sudo apt-get clean",
    ]
  }
}
