# SOC Lab: architecture

The current design is `lab-architecture.html` in this folder (open it in a browser).

- **Homelab:** Wazuh (manager, indexer, dashboard) at `192.168.1.155` on Proxmox, archiving to the NAS. Reached from GCP through the home Tailscale LXC, which advertises only `192.168.1.155/32`.
- **Legion laptop:** Atomic Red Team VMs behind an OPNsense gateway (later phase).
- **GCP (this repo):** VPC `10.10.0.0/16`, started on demand.
  - `ops` 10.10.10.0/24: Tailscale subnet router, always on, advertises only `targets`.
  - `targets` 10.10.20.0/24: `vuln-host`; the only VMs with a route home, and only to `192.168.1.155` on 1514/1515.
  - `artex` 10.10.40.0/24: ARTEX attacker (later phase), no route home, internet only through a Squid allowlist.

Built so far: network, router, vuln-host. Next GCP phase: ARTEX and the Squid proxy.
