# Tailscale policy for the SOC lab

Paste these sections into the tailnet policy file (admin console > Access controls) and merge them with what you already have. They let the GCP targets reach the homelab Wazuh on the two agent ports and nothing else, and let you reach the GCP targets.

```jsonc
{
  "tagOwners": {
    "tag:soc-gcp": ["autogroup:admin"], // GCP Tailscale router (lab/router.tf)
    "tag:wazuh":   ["autogroup:admin"]  // homelab Wazuh VM
  },

  // Approve the router's subnet route without a click in the console.
  "autoApprovers": {
    "routes": { "10.10.20.0/24": ["tag:soc-gcp"] }
  },

  "grants": [
    // GCP targets -> Wazuh: agent events (1514) and enrollment (1515) only.
    { "src": ["10.10.20.0/24"], "dst": ["tag:wazuh"], "ip": ["tcp:1514", "tcp:1515"] },

    // You -> GCP targets: apps and SSH.
    { "src": ["autogroup:admin"], "dst": ["10.10.20.0/24"], "ip": ["*"] },

    // You -> the router (Tailscale SSH) and the Wazuh dashboard.
    { "src": ["autogroup:admin"], "dst": ["tag:soc-gcp"], "ip": ["*"] },
    { "src": ["autogroup:admin"], "dst": ["tag:wazuh"],   "ip": ["tcp:443", "tcp:22"] }
  ],

  "ssh": [
    { "action": "check", "src": ["autogroup:admin"], "dst": ["tag:soc-gcp"], "users": ["root", "autogroup:nonroot"] }
  ]
}
```

Nothing grants `tag:wazuh` or the home LAN to anything in GCP beyond those two ports, and the Wazuh API (55000) is not on the tailnet at all.

## On the homelab Wazuh VM

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --advertise-tags=tag:wazuh --accept-routes
tailscale ip -4    # -> wazuh_manager_address in lab/terraform.tfvars
```

`--accept-routes` is required: the GCP router doesn't SNAT, so agent traffic arrives from 10.10.20.x and Wazuh must send its replies back through the tailnet.

Create the agent group before the first apply, if you set `wazuh_agent_group`:

```bash
sudo /var/ossec/bin/agent_groups -a -g gcp-targets -q
```
