locals {
  # 10.10.0.0/16, one /24 per role. Doesn't overlap the home LAN (192.168.1.0/24).
  subnets = {
    ops     = { cidr = "10.10.10.0/24" } # Tailscale router (later: Squid egress proxy)
    targets = { cidr = "10.10.20.0/24" } # vuln-host: the only subnet with a route home
    artex   = { cidr = "10.10.40.0/24" } # ARTEX attacker (later phase): no route home
  }

  tailnet_cidr = "100.64.0.0/10" # Tailscale's address range (your Mac when you reach the apps)
  wazuh_cidr   = "${var.wazuh_manager_address}/32"
  wazuh_ports  = ["1514", "1515"] # agent events, agent enrollment
  iap_cidr     = "35.235.240.0/20"

  # Network tags. Firewall rules and the route home key off these.
  tag_router = "ts-router"
  tag_target = "lab-target"
  tag_artex  = "lab-artex"
}

resource "google_compute_network" "vpc" {
  name                    = "${var.name_prefix}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.enabled]
}

resource "google_compute_subnetwork" "subnet" {
  for_each = local.subnets

  name                     = "${var.name_prefix}-${each.key}"
  ip_cidr_range            = each.value.cidr
  region                   = var.region
  network                  = google_compute_network.vpc.id
  private_ip_google_access = true
}

# ---------- Egress: Cloud NAT ----------
# ops (Tailscale needs the internet) and targets (apt, images) only. artex is
# left out: in its phase it reaches the internet only through the Squid proxy.

resource "google_compute_router" "router" {
  name    = "${var.name_prefix}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat" {
  name                               = "${var.name_prefix}-nat"
  router                             = google_compute_router.router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  # Keeps the router's public port stable per peer, so Tailscale can make
  # direct WireGuard connections instead of relaying through DERP.
  enable_endpoint_independent_mapping = true

  dynamic "subnetwork" {
    for_each = toset(["ops", "targets"])
    content {
      name                    = google_compute_subnetwork.subnet[subnetwork.value].id
      source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
    }
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# ---------- Route home ----------
# One route, to the Wazuh manager's LAN address only, via the router and then
# the home Tailscale gateway. Only VMs tagged lab-target get it; ARTEX (and
# anything untagged) has no route home at all.

resource "google_compute_route" "to_wazuh" {
  name                   = "${var.name_prefix}-to-wazuh"
  network                = google_compute_network.vpc.id
  dest_range             = local.wazuh_cidr
  next_hop_instance      = google_compute_instance.ts_router.self_link
  next_hop_instance_zone = var.zone
  priority               = 100
  tags                   = [local.tag_target]
}

# Replies to you. When you open an app from your Mac, the router keeps your
# tailnet address as the source, so vuln-host answers 100.x.y.z and needs this
# route back through the router. New connections from targets into the tailnet
# are still blocked: the egress firewall only opens Wazuh's two ports, and the
# Tailscale policy only grants tag:soc-gcp those ports.
resource "google_compute_route" "tailnet_replies" {
  name                   = "${var.name_prefix}-tailnet-replies"
  network                = google_compute_network.vpc.id
  dest_range             = local.tailnet_cidr
  next_hop_instance      = google_compute_instance.ts_router.self_link
  next_hop_instance_zone = var.zone
  priority               = 100
  tags                   = [local.tag_target]
}

# ---------- Firewall: ingress ----------
# GCP denies all ingress by default; these are the only openings.

resource "google_compute_firewall" "allow_iap_ssh" {
  name          = "${var.name_prefix}-allow-iap-ssh"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.iap_cidr]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# Agent traffic arrives at the router on its way home.
resource "google_compute_firewall" "allow_targets_to_router" {
  name          = "${var.name_prefix}-allow-targets-to-router"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.subnets.targets.cidr]
  target_tags   = [local.tag_router]

  allow {
    protocol = "tcp"
    ports    = local.wazuh_ports
  }
}

# You, over the tailnet, to the apps and SSH. The router doesn't SNAT, so the
# source is your tailnet address.
resource "google_compute_firewall" "allow_tailnet_to_targets" {
  name          = "${var.name_prefix}-allow-tailnet-to-targets"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.tailnet_cidr]
  target_tags   = [local.tag_target]

  allow {
    protocol = "tcp"
    ports    = concat(["22", "80"], [for a in values(local.apps) : tostring(a.public)])
  }
  allow { protocol = "icmp" }
}

# ---------- Firewall: egress ----------
# Deny everything, then open what each role needs. (The metadata server is
# outside the firewall's reach; vuln-host blocks it for containers itself.)

resource "google_compute_firewall" "deny_all_egress" {
  name               = "${var.name_prefix}-deny-all-egress"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 65000
  destination_ranges = ["0.0.0.0/0"]

  deny { protocol = "all" }
}

resource "google_compute_firewall" "allow_router_egress" {
  name               = "${var.name_prefix}-allow-router-egress"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = ["0.0.0.0/0"]
  target_tags        = [local.tag_router]

  allow { protocol = "tcp" }
  allow { protocol = "udp" }
  allow { protocol = "icmp" }
}

resource "google_compute_firewall" "allow_targets_to_wazuh" {
  name               = "${var.name_prefix}-allow-targets-to-wazuh"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = [local.wazuh_cidr]
  target_tags        = [local.tag_target]

  allow {
    protocol = "tcp"
    ports    = local.wazuh_ports
  }
}

# Packer's temporary build VM (in ops, tagged packer-build) downloads packages
# and images. Nothing else carries the tag, and the VM exists only during a build.
resource "google_compute_firewall" "allow_build_egress" {
  name               = "${var.name_prefix}-allow-build-egress"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = ["0.0.0.0/0"]
  target_tags        = ["packer-build"]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
}

resource "google_compute_firewall" "allow_targets_setup_egress" {
  count              = var.targets_setup_egress ? 1 : 0
  name               = "${var.name_prefix}-allow-targets-setup-egress"
  network            = google_compute_network.vpc.id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = ["0.0.0.0/0"]
  target_tags        = [local.tag_target]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
}

output "subnets" {
  description = "Subnet name -> CIDR."
  value       = { for k, s in google_compute_subnetwork.subnet : k => s.ip_cidr_range }
}
