# SOC Lab: architecture

The current design is `lab-architecture.html` in this folder (open it in a browser).

- **Homelab:** Wazuh (manager, indexer, dashboard) on Proxmox, archiving to the NAS. Joined to Tailscale as `tag:wazuh`.
- **Legion laptop:** Atomic Red Team VMs behind an OPNsense gateway (later phase).
- **GCP (this repo):** VPC `10.10.0.0/16`, started on demand.
  - `ops` 10.10.10.0/24: Tailscale subnet router, always on, advertises only `targets`.
  - `targets` 10.10.20.0/24: `vuln-host`; the only VMs with a route to the tailnet, and only to Wazuh on 1514/1515.
  - `artex` 10.10.40.0/24: ARTEX attacker (later phase), no route home, internet only through a Squid allowlist.

Built so far: network, router, vuln-host. Next GCP phase: ARTEX and the Squid proxy.
