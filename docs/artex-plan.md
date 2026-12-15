# GCP phase 2: ARTEX

**Status (2026-12-15): built.** ARTEX 0.7.2 runs on `soc-lab-artex` (10.10.40.10) behind `soc-lab-egress-proxy` (10.10.10.20), both from Packer images. `make artex-verify` passes all 14 fence checks. Below is the design as built; the open decisions at the end were settled with defaults: v0.7.2, DeepSeek via OpenRouter, e2-standard-2, separate proxy VM.

ARTEX (github.com/BaaRai/ARTEX) is an AI agent framework that runs offensive tasks with an LLM. In this lab it attacks vuln-host, and Wazuh on vuln-host shows what was detected. ARTEX itself never gets a path home.

## What gets built

| Piece | Where | Size | Up when |
|---|---|---|---|
| `artex-1` | `artex` subnet 10.10.40.0/24 | e2-standard-2, 60 GB (Postgres + 2 GB per task worker) | on demand, with vuln-host |
| `egress-proxy` (Squid) | `ops` subnet 10.10.10.0/24 | e2-micro | on demand, with ARTEX |
| ARTEX image | Packer, family `soc-lab-artex` | ARTEX at a pinned tag, containers prebuilt | rebuilt when the tag changes |

`artex` has no Cloud NAT and no route home. Its only ways out are the proxy (LLM API) and vuln-host's app ports.

## Network rules (`lab/artex.tf`)

| From | To | Ports | Why |
|---|---|---|---|
| artex-1 | vuln-host | 80, 3000, 8081, 5000, 8880, 8026 | attack traffic |
| artex-1 | egress-proxy | 3128 | LLM API calls |
| egress-proxy | internet | 443 | Squid allowlist: `openrouter.ai`, `api.deepseek.com`, `api.anthropic.com` |
| IAP | artex-1, egress-proxy | 22 | admin; ARTEX UI through an IAP tunnel on 8787 |
| everything else from artex-1 | anywhere | all | denied (existing deny-all egress, no NAT, no route) |

vuln-host keeps every rule it has now; the only addition is ingress from 10.10.40.0/24 on the app ports.

Because the router only masquerades 10.10.20.0/24 and the route home is tagged for targets only, ARTEX can't reach the tailnet, 192.168.1.155 or anything else at home even if it gets root on its VM.

## Secrets

- OpenRouter API key and Postgres password: from `.env` (`ARTEX_LLM_API_KEY`, `ARTEX_POSTGRES_PASSWORD`) into instance metadata; the boot script writes `/opt/artex/.env`. Not baked into the image.
- ARTEX worker containers are blocked from the metadata server (same DOCKER-USER rule as vuln-host), so tasks can't read those values back.
- Set a spend limit on the OpenRouter key.

## Telemetry

No live Wazuh agent on ARTEX: that would need a route home, which is the one thing ARTEX must not have. Instead:

- **Detection side, live:** vuln-host's agent already ships every request. ARTEX traffic arrives from 10.10.40.x (no NAT in between), so in Wazuh `srcip: 10.10.40.*` is ARTEX.
- **Ground truth, after each run:** `make artex-export` dumps ARTEX's Postgres (tasks, activity, tool and LLM usage) and copies it to the Rogue-AI `data/raw/lab/` area, as was done on 2026-12-14. Comparing ARTEX's own log of what it did with Wazuh's alerts shows what was missed.

## Run cycle

1. `make reset-vuln-host`: recreate vuln-host from its image (clean apps, same agent, same 10.10.20.10).
2. `make artex-up`: start egress-proxy and artex-1.
3. Open the ARTEX UI through the IAP tunnel, approve `10.10.20.10` as the target scope, run the task.
4. `make artex-export`, then `make artex-down`.
5. Review Wazuh alerts for `srcip: 10.10.40.*` in the run window.

## Increments

1. **Network + proxy:** `artex` firewall rules, egress-proxy VM with the Squid allowlist. Verify: proxy allows openrouter.ai, refuses example.com.
2. **ARTEX image:** Packer template (clone at pinned tag, `docker compose build`, pre-pull worker images). Builds on the `packer-build` path vuln-host uses.
3. **artex-1 VM** from the image, secrets via metadata, Makefile targets (`artex-up/down/export`, `reset-vuln-host`).
4. **Fence check** (port of Rogue-AI `infra/artex/verify-artex.sh`), every line must pass before the first task:
   - reaches vuln-host app ports; cannot reach vuln-host SSH, the router, 192.168.1.155, any 100.x address;
   - proxy allows openrouter.ai, blocks example.com; no direct internet;
   - containers cannot reach the metadata server.
5. **First run and review:** one ARTEX task against Juice Shop, export, compare with Wazuh alerts.

## Cost while running

About $0.07/hour for artex-1 plus about $0.01/hour for the proxy, on top of vuln-host. LLM usage is billed by OpenRouter. Stopped: disks only (~$6/month for artex-1's 60 GB), or about $1/month if destroyed and rebuilt from the image.

## Decisions needed

- **ARTEX version:** the last pinned tag was v0.7.1 (2026-12-10). Check for a newer one before baking.
- **Model:** previously DeepSeek via OpenRouter. Keep it, or compare several (the Rogue-AI harness was built to be model-agnostic)?
- **Parallel tasks:** e2-standard-2 fits one or two workers; e2-standard-4 if you want more.
- **Proxy placement:** a separate e2-micro (planned here, about $6/month only if left running) or Squid on the Tailscale router. The router option saves a VM but puts ARTEX's only exit on the box that also connects to home, so I'd keep them apart.
