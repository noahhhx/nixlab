# Tailscale

Every server joins my tailnet. I reach the servers, deploy to them, and connect them to the rest of the homelab over it. The `tailscale` feature lives in `modules/networking/tailscale.nix`. The `server` bundle imports it, so every host gets it.

## Why the servers use Tailscale

- **A host name is enough to reach a host.** MagicDNS resolves a host name, such as `mini1`, on every device in the tailnet. deploy-rs connects to that name, so the repo never holds an address. A public repo must not hold one. [secrets.md](../secrets.md) explains why.
- **The home router opens no port.** The home connection accepts no inbound traffic. Tailscale connects outbound and gets through NAT, so I can deploy from outside the house.
- **Only my devices get in.** Tailscale encrypts traffic with WireGuard. A device must be logged in to my tailnet to send any traffic to a server.
- **The rest of the homelab is already on it.** The laptop, the Windows PC, and the VPS are tailnet members. The VPS reaches home services over the tailnet today. A service that moves to a new server stays reachable the same way, with no new network setup.

## What the module sets

| Setting | Effect |
|---|---|
| `services.tailscale.enable = true` | Runs `tailscaled`. |
| `services.tailscale.openFirewall = true` | Opens UDP port 41641, the default `services.tailscale.port`. Peers then connect to the host directly instead of through a Tailscale DERP relay. |
| `networking.firewall.trustedInterfaces = [ "tailscale0" ]` | The firewall accepts all traffic that arrives over the tailnet. A service on any port is reachable from every tailnet device without its own firewall rule. |

Because `tailscale0` is trusted, the tailnet access controls are the only filter on that path. A service that must not be reachable from every tailnet device needs its own access check.

## What the module does not set

- **No auth key.** You join each host by hand with `sudo tailscale up`, so no Tailscale credential is in the repo. The host keeps its node key in `/var/lib/tailscale`. A reinstall wipes that directory, and the host must join again.
- **No Tailscale SSH.** The servers run OpenSSH from the [`ssh` feature](ssh.md). deploy-rs connects to OpenSSH as `root` over the tailnet.
- **No subnet routes and no exit node.** `services.tailscale.useRoutingFeatures` keeps its default, `"none"`.
- **No access controls and no key expiry.** Both live in the Tailscale admin console, not in the repo. Disable key expiry for each server, so that a server never drops off the tailnet. No tags or access controls exist yet.

## Planned: the agent tag

This is planned and not yet applied. The `hermes-agent` host will join with `tag:agent`. The tailnet policy will then replace its allow-all rule with grants. My devices reach each other and `tag:agent`. No grant has `tag:agent` as its source, so the agent starts no connection to any tailnet device. Tailscale filters packets on the receiving node, so root on the agent's host cannot bypass the policy. The policy applies to every device, so it is applied deliberately, after reading the live one. See [hermes.md](hermes/hermes.md) for the agent.

## What depends on Tailscale

- **deploy-rs.** `hosts.<name>.deploy.hostname` defaults to the host name, which MagicDNS resolves. To use another address, see [Use a different deploy address](../add-a-host.md#use-a-different-deploy-address).
- **The secret rules.** Tailscale addresses and the tailnet domain are private facts. Refer to a host by its MagicDNS name. See [secrets.md](../secrets.md).
- **SSH.** Port 22 is open on every interface, so nixos-anywhere can install over the LAN. [ssh.md](ssh.md) notes the plan to restrict port 22 to `tailscale0` once every host is on the tailnet.
- **The VM test.** `vmTests.tailscale` in `modules/networking/tailscale.nix` checks that `tailscaled.service` starts. `vm-test-server` runs it. The test VM has no internet access, so the test cannot check that a host joins the tailnet.

## Common tasks

- To join a new host, follow step 6 of [add-a-host.md](../add-a-host.md).
- To check which hosts are online, run `tailscale status` on the laptop.
- To rejoin a reinstalled host, first remove its old machine entry in the admin console. Otherwise Tailscale names the new node `<name>-1`, and MagicDNS resolves `<name>` to the old, offline node. Then run `sudo tailscale up` on the host and disable key expiry again.
