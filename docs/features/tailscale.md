# Tailscale

Joins every server to my tailnet. The module is `modules/networking/tailscale.nix`.

## Why

- MagicDNS resolves host names, so the repo holds no address.
- The home router opens no port, and I can deploy from anywhere.
- Only devices on the tailnet get in, over WireGuard.

## What the module sets

| Setting | Effect |
|---|---|
| `services.tailscale.enable = true` | Runs `tailscaled`. |
| `services.tailscale.openFirewall = true` | Opens UDP 41641, so peers connect directly instead of through a relay. |
| `networking.firewall.trustedInterfaces = [ "tailscale0" ]` | Accepts all traffic from the tailnet. |

Every port is open to the tailnet, so a service that needs protection must have its own login.

## What the module does not set

- **An auth key.** Each host joins by hand, and keeps its node key in `/var/lib/tailscale`.
- **Access controls and key expiry.** Both live in the Tailscale admin console. Disable key expiry for each server.
- **An exit node.** The [mullvad-exit-node](mullvad-exit-node.md) feature adds one.

## What depends on it

- deploy-rs reaches each host by its MagicDNS name.
- Apps with no open LAN port are reachable only this way.

## Common tasks

- **Join a new host.** Follow [add-a-host.md](../add-a-host.md), step 6.
- **See which hosts are online.** Run `tailscale status`.
- **Rejoin a reinstalled host.** Remove its old entry in the admin console first, or the new node becomes `<name>-1`. Then run `sudo tailscale up`, and disable key expiry again.
