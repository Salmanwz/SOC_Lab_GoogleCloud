# Bakes vuln-host: Docker, nginx, every app image, crAPI and the Wazuh agent
# with its enrollment key, so a VM from this image is ready in a couple of
# minutes and is always the same Wazuh agent. Run via `make image-vuln-host`.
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

source "googlecompute" "vuln_host" {
  project_id   = var.project_id
  zone         = var.zone
  machine_type = "e2-standard-2" # same as vuln-host, so the bake matches what runs
  disk_size    = 40
  disk_type    = "pd-balanced"

  source_image_family     = "ubuntu-2404-lts-amd64"
  source_image_project_id = ["ubuntu-os-cloud"]

  # Builds inside the lab VPC: ops subnet (has Cloud NAT), tag packer-build
  # (the only tag with general 80/443 egress). No public IP; SSH over IAP.
  network          = "soc-lab-vpc"
  subnetwork       = "soc-lab-ops"
  tags             = ["packer-build"]
  use_iap          = true
  use_internal_ip  = true
  omit_external_ip = true
  ssh_username     = "packer"
  metadata = {
    enable-oslogin = "FALSE" # Packer brings its own throwaway key
  }

  image_name        = "soc-lab-vuln-host-${local.stamp}"
  image_family      = "soc-lab-vuln-host"
  image_description = "vuln-host: Juice Shop, DVWA, VAmPI, crAPI behind nginx; Wazuh agent with baked key"
  image_labels      = { env = "lab", role = "vuln-host" }
  state_timeout     = "20m" # big images take longer than the 5m default to register
}

build {
  sources = ["source.googlecompute.vuln_host"]

  # The enrollment key first: the script installs it before the agent starts.
  provisioner "file" {
    source      = "secrets/vuln-host-client.keys"
    destination = "/tmp/wazuh-client.keys"
  }

  # The same script vuln-host runs at boot, rendered by OpenTofu.
  provisioner "file" {
    source      = ".build/vuln-host.sh"
    destination = "/tmp/vuln-host.sh"
  }

  provisioner "shell" {
    inline = ["sudo bash /tmp/vuln-host.sh"]
  }

  # Record what's baked, then leave a clean disk: no build-time logs, agent
  # state or SSH host keys.
  provisioner "shell" {
    inline = [
      "sudo docker image ls --digests | sudo tee /opt/vuln-lab/IMAGE_VERSIONS",
      "dpkg-query -W wazuh-agent | sudo tee -a /opt/vuln-lab/IMAGE_VERSIONS",
      "sudo systemctl stop wazuh-agent nginx",
      "sudo find /var/log/nginx /var/ossec/logs -type f -name '*.log' -exec truncate -s 0 {} +",
      "sudo rm -f /tmp/vuln-host.sh /tmp/wazuh-client.keys /etc/ssh/ssh_host_*",
      "sudo apt-get clean",
    ]
  }
}
