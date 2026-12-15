# SOC_Lab_GoogleCloud

The GCP half of an agentic SOC lab. Wazuh runs in the homelab; this repo builds the on-demand cloud targets that report to it over Tailscale. Full picture: `docs/lab-architecture.html`.

## Layout

- `lab/`: OpenTofu for the VPC (`ops`, `targets`, `artex` subnets), the always-on Tailscale router, and `vuln-host` (Juice Shop, DVWA, VAmPI, crAPI behind nginx, with a Wazuh agent).
- `ansible/`: pushes `local_rules.xml` to the homelab Wazuh manager.
- `docs/`: architecture page and the Tailscale policy.

## First build

1. Have the home Tailscale LXC advertise Wazuh (`192.168.1.155/32`) and add the policy: `docs/tailscale-acl.md`.
2. `cp .env.example .env` and add `TS_AUTHKEY` (only used for this first build).
3. `cp lab/terraform.tfvars.example lab/terraform.tfvars` and fill in the Wazuh version.
4. First build from plain Ubuntu (~15 min): `make init`, then
   `tofu -chdir=lab apply -var use_ts_router_image=false -var use_vuln_host_image=false -var targets_setup_egress=true`.
   The router joins the tailnet with the auth key; vuln-host installs everything and enrolls in Wazuh.
5. Save both identities: `make state-ts-router` and `make agent-key-vuln-host` (into gitignored `packer/secrets/`).
6. Bake both images: `make image-ts-router` (~7 min) and `make image-vuln-host` (~12 min).
7. `make apply`: both VMs are rebuilt from the images, as the same tailnet node and the same Wazuh agent, with vuln-host offline.

## Day to day

| Command | What it does | Ready in |
|---|---|---|
| `make apply` | Build the router and vuln-host from their images | ~3.5 min |
| `make teardown` | Destroy both VMs; network, address and images stay | ~1.5 min |
| `make up` / `make down` | Start / stop both VMs, keeping their disks | ~3 min |
| `make reset-vuln-host` | Fresh vuln-host from the image after a dirty exercise | ~3.5 min |
| `make status` | What's running | |

Apps, over the tailnet, at `10.10.20.10`: Juice Shop `:3000`, DVWA `:8081`, VAmPI `:5000`, crAPI `:8880` (mail `:8026`).

Torn down, the lab costs about $0.75/month for the four stored images. Running: vuln-host and artex-1 about $0.07/hour each, the proxy about $0.01/hour; the router is free tier.

## ARTEX (phase 2)

ARTEX 0.7.2 attacks vuln-host from `soc-lab-artex` (10.10.40.10). Its only exits are vuln-host's app ports and `soc-lab-egress-proxy` (10.10.10.20), a Squid allowlist for the LLM API. No NAT, no route home. Design: `docs/artex-plan.md`.

| Command | What it does |
|---|---|
| `make artex-verify` | Fence check on artex-1: every line must PASS before a task |
| `make artex-ui` | Tunnel the UI to http://localhost:8787 (keep it running) |
| `make artex-setup-token` | First-run setup token (each rebuilt artex-1 starts fresh) |
| `make artex-export` | Dump ARTEX's database to `../Rogue-AI/data/raw/lab/` after a run |
| `make artex-up` / `make artex-down` | Start / stop artex-1 and the proxy |
| `make image-artex` / `make image-egress-proxy` | Rebake (new ARTEX release: bump `artex_version` and `ARTEX_VERSION`) |

Put an OpenRouter key in `.env` as `ARTEX_LLM_API_KEY` (with a spend limit), then `make apply`: the key reaches the VM through instance metadata and ARTEX picks it up on its next boot (`make artex-down artex-up`). In ARTEX, approve `10.10.20.10` as the target. In Wazuh, ARTEX's traffic is everything on vuln-host with `srcip: 10.10.40.10`.

## Baked identities

Each image carries a secret: the router's Tailscale node state and vuln-host's Wazuh agent key. That's what makes a rebuild the same node and the same agent, with no auth key or re-enrollment. Consequences:

- Run one copy of each image at a time.
- The secrets live in `packer/secrets/` (gitignored) and inside the project-private images. Don't share the images.
- If you remove the router from the Tailscale admin console, or delete agent 001 in Wazuh, the baked identity stops working: rebuild that VM from plain Ubuntu (step 4's flags), save its new identity and rebake.

## Updating

`make image-vuln-host` bakes the newest app versions; `make image-ts-router` the newest Tailscale. Then `make apply` replaces the VM with the new image.
