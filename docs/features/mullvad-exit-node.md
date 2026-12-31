# Mullvad exit node

Sends the host's internet traffic through a Mullvad exit node on Tailscale, with a kill switch for chosen users. The module is `modules/networking/mullvad-exit-node.nix`.

## Why

- **The exit node hides the home address.** It covers the whole host. LAN traffic stays outside it.
- **The kill switch stops leaks.** If the exit node is gone, a tunnel-only user gets errors. Every other user falls back to the home address.
- **A script picks the node.** Tailscale's `auto:any` can choose an exit node that is not Mullvad's.

## What the module sets

| Setting | Effect |
|---|---|
| `services.tailscale.useRoutingFeatures` | `client`, so the host can use an exit node. |
| `networking.nftables.enable` | On, for the firewall and the kill switch. |
| `nixlab-tunnel-only.content` | The kill switch, described below. `nixlab-tunnel-only.family` is `inet`, for IPv4 and IPv6. |
| `assertions` | Fails the build when a tunnel-only user has no static uid. |
| `mullvad-exit-node.serviceConfig.ExecStart` | Runs the selection script. `serviceConfig.Type` is `oneshot`, with `mullvad-exit-node.description`, `mullvad-exit-node.after`, and `mullvad-exit-node.path`. |
| `mullvad-exit-node.restartIfChanged` | Off, so a deploy neither runs nor fails the unit. |
| `timerConfig.OnBootSec` | One minute, then every 5 minutes with `timerConfig.OnUnitActiveSec`. `mullvad-exit-node.wantedBy` is `timers.target`. |

The module adds two options:

- `nixlab.mullvadExitNode.countries`: country codes in order of preference. The default is `[ "NL" ]`.
- `nixlab.mullvadExitNode.tunnelOnlyUsers`: the users behind the kill switch. The default is none.

### The kill switch

The nftables table rejects two kinds of packet on any interface except `lo` and `tailscale0`:

- One sent by a tunnel-only user.
- One with a tailnet source address. This catches packets that no longer have an owner, such as those of a closing connection.

### The selection script

1. If Tailscale is not running, it does nothing.
2. If the device sees no Mullvad node, it fails and asks for the grant.
3. It keeps the current node if that is a Mullvad node, online, in an allowed country, and confirmed by `am.i.mullvad.net`. If that checker gives no answer, a reply from `cloudflare.com` is enough.
4. Otherwise it picks a random node among those with the highest priority, in the first country that has one online.

It allows LAN access, so LAN clients still reach the host.

## What the module does not set

- **Login and grant.** [Join the tailnet](tailscale.md) by hand, and grant the device the Mullvad add-on in the Tailscale admin console.
- **DNS.** A tunnel-only user's lookups must go through the tunnel, or the kill switch rejects them. MagicDNS does this. [Check that no LAN resolver is in use](../hosts/nas.md#check-the-tunnel).
- **A guard on the choice of node.** The kill switch checks the interface only. An exit node set by hand stays until the next timer run, at most 5 minutes.

## What depends on it

[media-stack](media-stack.md) puts `qbittorrent` behind the kill switch, and [stalled-downloads](stalled-downloads.md) puts its own user there.

## Common tasks

- Check the node: `tailscale status` marks it with `exit node`.
- Pick again now: `sudo systemctl start mullvad-exit-node`, then read `journalctl -u mullvad-exit-node`.
- See what was blocked: `sudo nft list table inet nixlab-tunnel-only` shows the counters.
- Protect another user: add it to `tunnelOnlyUsers`, and give it a static uid.
