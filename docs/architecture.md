# SOC Lab: architecture

The current design is `lab-architecture.html` in this folder (open it in a browser).

- **Homelab:** Wazuh (manager, indexer, dashboard) at `192.168.1.155` on Proxmox, archiving to the NAS. Reached from GCP through the home Tailscale LXC, which advertises only `192.168.1.155/32`.
- **Legion laptop:** Atomic Red Team VMs behind an OPNsense gateway (later phase).
- **GCP (this repo):** VPC `10.10.0.0/16`, started on demand.
  - `ops` 10.10.10.0/24: Tailscale subnet router, advertises only `targets`. Built from a Packer image carrying its tailnet identity.
  - `targets` 10.10.20.0/24: `vuln-host` at 10.10.20.10, from a Packer image carrying its Wazuh agent key; the only VM with a route home, and only to `192.168.1.155` on 1514/1515. No internet.
  - `artex` 10.10.40.0/24: ARTEX attacker (later phase), no route home, internet only through a Squid allowlist.

Built so far: network, router, vuln-host, both as images (teardown to ready in ~3.5 min). Next GCP phase: ARTEX and the Squid proxy (`artex-plan.md`).
