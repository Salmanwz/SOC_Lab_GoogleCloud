# Bakes artex-1: Docker, ARTEX's compose files at a pinned release, and every
# ARTEX image (panel, runner, worker, egress proxy, Postgres) already pulled,
# so artex-1 starts offline. No secrets: they arrive at boot from lab/artex.tf.
# Run via `make image-artex`.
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
variable "artex_version" {
  type    = string
  default = "0.7.2"
}

locals {
  stamp = formatdate("YYYYMMDD-hhmmss", timestamp())
}

source "googlecompute" "artex" {
  project_id   = var.project_id
  zone         = var.zone
  machine_type = "e2-standard-2"
  disk_size    = 50
  disk_type    = "pd-balanced"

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

  image_name        = "soc-lab-artex-${replace(var.artex_version, ".", "-")}-${local.stamp}"
  image_family      = "soc-lab-artex"
  image_description = "ARTEX ${var.artex_version} (GHCR images pre-pulled)"
  image_labels      = { env = "lab", role = "artex" }
  state_timeout     = "20m" # big images take longer than the 5m default to register
}

build {
  sources = ["source.googlecompute.artex"]

  # Pinned, verified digests (see the file's header). Only these get pulled.
  provisioner "file" {
    source      = "artex-${var.artex_version}.digests"
    destination = "/tmp/artex.digests"
  }

  provisioner "shell" {
    environment_vars = ["ARTEX_VERSION=${var.artex_version}"]
    execute_command  = "{{ .Vars }} sudo -E bash '{{ .Path }}'"
    inline = [
      "set -euo pipefail",
      "export DEBIAN_FRONTEND=noninteractive",
      "apt-get -o DPkg::Lock::Timeout=180 update -y",
      "apt-get -o DPkg::Lock::Timeout=180 install -y docker.io docker-compose-v2 git",
      "systemctl enable docker",
      "install -m 644 /tmp/artex.digests /opt/artex.digests",
      "git clone --depth 1 --branch \"v$ARTEX_VERSION\" https://github.com/BaaRai/ARTEX.git /opt/artex",
      # The compose files must come from the verified commit, not just the tag.
      "want=$(awk '$1==\"git-commit\"{print $2}' /opt/artex.digests); got=$(git -C /opt/artex rev-parse HEAD)",
      "[ \"$want\" = \"$got\" ] || { echo \"ARTEX tag v$ARTEX_VERSION is at $got, expected $want\" >&2; exit 1; }",
      "echo \"ARTEX v$ARTEX_VERSION $got\" > /opt/artex/LAB_VERSION",
      # Pull by digest only: a moved or replaced tag can't change what's baked.
      "awk '!/^#/ && $1!=\"git-commit\" && NF==2 {print $2}' /opt/artex.digests | while read -r ref; do docker pull -q \"$ref\"; done",
      "docker image ls --digests | tee -a /opt/artex/LAB_VERSION",
      "rm -f /etc/ssh/ssh_host_*",
      "apt-get clean",
    ]
  }
}
