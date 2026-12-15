# SOC_Lab_GoogleCloud

The GCP half of an agentic SOC lab. Wazuh runs in the homelab; this repo builds the on-demand cloud targets that report to it over Tailscale. Full picture: `docs/lab-architecture.html`.

## Layout

- `lab/`: OpenTofu for the VPC (`ops`, `targets`, `artex` subnets), the always-on Tailscale router, and `vuln-host` (Juice Shop, DVWA, VAmPI, crAPI behind nginx, with a Wazuh agent).
- `ansible/`: pushes `local_rules.xml` to the homelab Wazuh manager.
- `docs/`: architecture page and the Tailscale policy.

## First build

1. Have the home Tailscale LXC advertise Wazuh (`192.168.1.155/32`) and add the policy: `docs/tailscale-acl.md`.
2. `cp .env.example .env` and add `TS_AUTHKEY`.
3. `cp lab/terraform.tfvars.example lab/terraform.tfvars` and fill in the Wazuh version (the address is already `192.168.1.155`).
4. `make init && make plan && make apply`.
5. Check the agent shows up in Wazuh, then set `targets_setup_egress = false` and `make apply` again to take the targets offline.

## Day to day

- `make up` / `make down`: start and stop the lab VMs. Disks and agent keys survive a stop.
- `make status`: what's running.
- `tofu -chdir=lab output app_urls`: where each app is, over the tailnet.

The router stays on (free-tier e2-micro). Stopped VMs cost only their disks.
