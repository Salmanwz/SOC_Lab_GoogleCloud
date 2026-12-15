# Tailscale setup for the SOC lab

GCP agents reach the homelab Wazuh (`192.168.1.155`) through your existing home Tailscale LXC, which advertises only that one address. Nothing is installed on the Wazuh VM.

```
vuln-host 10.10.20.x -> GCP ts-router (masquerades to its tailnet IP)
  => tailnet => home LXC gateway (SNATs to its LAN IP) -> Wazuh 192.168.1.155:1514/1515
```

## 1. Home LXC gateway

```bash
# Forwarding (an LXC that never routed usually has it off)
echo 'net.ipv4.ip_forward = 1' | sudo tee /etc/sysctl.d/99-tailscale.conf
sudo sysctl -p /etc/sysctl.d/99-tailscale.conf

# Advertise Wazuh only, not the whole LAN
sudo tailscale set --advertise-routes=192.168.1.155/32

# Drop unexpected inbound traffic on this routing node (second layer behind the ACL)
sudo tailscale set --stateful-filtering=true
```

Give Wazuh a DHCP reservation so `192.168.1.155` never moves.

## 2. Tailnet policy

Merge these into the policy file (admin console > Access controls). **If the file still has the default allow-all grant** (`"src": ["*"], "dst": ["*"]`), **replace it** with explicit grants first. Otherwise the GCP router could reach every device on your tailnet.

```jsonc
{
  "tagOwners": {
    "tag:soc-gcp": ["autogroup:admin"] // GCP Tailscale router (lab/router.tf)
  },

  "autoApprovers": {
    "routes": {
      "10.10.20.0/24":    ["tag:soc-gcp"],     // GCP targets subnet
      "192.168.1.155/32": ["autogroup:admin"]  // Wazuh, advertised by the home LXC
    }
  },

  "grants": [
    // GCP router (carrying vuln-host agents) -> Wazuh: events and enrollment only.
    { "src": ["tag:soc-gcp"], "dst": ["192.168.1.155/32"], "ip": ["tcp:1514", "tcp:1515"] },

    // You -> GCP targets (apps, SSH) and the router (Tailscale SSH).
    { "src": ["autogroup:admin"], "dst": ["10.10.20.0/24"], "ip": ["*"] },
    { "src": ["autogroup:admin"], "dst": ["tag:soc-gcp"],   "ip": ["*"] }

    // ...plus your existing grants for your own devices and homelab.
  ],

  "ssh": [
    { "action": "check", "src": ["autogroup:admin"], "dst": ["tag:soc-gcp"], "users": ["root", "autogroup:nonroot"] }
  ]
}
```

`tag:soc-gcp` gets nothing but `192.168.1.155` on two ports: no other homelab device, no exit node, and not the Wazuh API (55000).

## 3. Auth key for the GCP router

Admin console > Settings > Keys > Generate auth key: reusable, pre-approved, tag `tag:soc-gcp`. Put it in `.env` as `TS_AUTHKEY`.

## 4. Wazuh manager

Nothing to install. Wazuh runs as the official single-node Docker stack, which publishes 1514/1515 on the host. Set `wazuh_version` to the manager image's tag (`docker ps | grep wazuh-manager`). If you set `wazuh_agent_group`, create the group first:

```bash
docker exec $(docker ps -qf name=wazuh.manager) /var/ossec/bin/agent_groups -a -g gcp-targets -q
```

All GCP agents appear in Wazuh from the LXC's LAN address, because of the two address rewrites above. Wazuh identifies agents by their keys, so alerts still name the right host.

## Checks after `make apply`

```bash
tailscale status | grep soc-lab-ts-router        # router online, route 10.10.20.0/24 approved
# on vuln-host (gcloud compute ssh soc-lab-vuln-host --tunnel-through-iap):
nc -zv 192.168.1.155 1514                         # reaches Wazuh
sudo /var/ossec/bin/wazuh-control status          # agent running
```
