# Mullvad exit node

A host with this feature sends its internet traffic out through a Mullvad exit node on Tailscale, and it blocks chosen users from sending anything out any other way. The exit node covers the whole host. The block covers only the chosen users. If the exit node is gone, the host's other traffic falls back to the home address. The `mullvad-exit-node` feature lives in `modules/networking/mullvad-exit-node.nix`. The [media-stack feature](media-stack.md) imports it, and the `nas` host uses it for qBittorrent.

## Why the host uses it

- **Torrent traffic must not show my home address.** Tailscale's Mullvad add-on gives the tailnet Mullvad exit nodes. An exit node set on the host moves the host's whole default route into the tunnel, so all of the host's internet traffic uses it, not only the tunnel-only users'. LAN traffic stays outside it.
- **The exit node must be a Mullvad node.** `tailscale set --exit-node=auto:any` is wrong on this tailnet. The VPS also advertises an exit node, and Tailscale prefers a candidate that has a DERP home over every Mullvad node, because Mullvad nodes have none. `tailscale exit-node suggest` here returns the VPS. A script picks a Mullvad node by itself and never picks another kind.
- **A dead tunnel must not turn into a leak, for the tunnel-only users.** The kill switch rejects their packets that would leave over any interface except loopback and `tailscale0`. With no exit node, or a broken one, those users get errors and nothing leaves the LAN. Other users have no such block, and they use the home address then.

## What the module sets

| Setting | Effect |
|---|---|
| `services.tailscale.useRoutingFeatures = "client"` | Lets the host use an exit node. |
| `networking.nftables.enable = true` | Uses nftables for the firewall and for the kill switch. |
| `networking.nftables.tables.nixlab-tunnel-only.family` | `inet`, so the rule covers IPv4 and IPv6. |
| `networking.nftables.tables.nixlab-tunnel-only.content` | One `output` chain with policy accept and three rules. Each counts and rejects. The first matches a packet whose `meta skuid` is a tunnel-only user's uid and whose `oifname` is not `lo` or `tailscale0`. The second and third match any packet whose source is in `100.64.0.0/10` or `fd7a:115c:a1e0::/48`, the tailnet's addresses, and whose `oifname` is not `lo` or `tailscale0`. A packet that has no owning socket, such as one from a connection in `TIME_WAIT`, has no uid, so the first rule cannot catch it. Tailscale's own traffic leaves with the LAN address, and so does Jellyfin's reply to a LAN client, so neither matches. The table exists only when `nixlab.mullvadExitNode.tunnelOnlyUsers` is not empty. The rules use numeric uids, because the build checks the ruleset in a sandbox that has no users. Read the counters with `sudo nft list table inet nixlab-tunnel-only`. |
| `assertions` | Fails the build when a tunnel-only user has no static `users.users.<name>.uid`. |
| `systemd.services.mullvad-exit-node.serviceConfig.Type` | `oneshot`. |
| `systemd.services.mullvad-exit-node.serviceConfig.ExecStart` | Runs the selection script with `nixlab.mullvadExitNode.countries`. The next section describes it. |
| `systemd.services.mullvad-exit-node.path` | Puts the `tailscale` of `services.tailscale.package` on the unit's path. The script's own path holds `jq`, `curl`, and `coreutils`, so that the test can put a fake `tailscale` in front. |
| `systemd.services.mullvad-exit-node.restartIfChanged` | `false`. A deploy neither runs nor fails this unit, and the timer runs it. |
| `systemd.services.mullvad-exit-node.description` | The unit's description. |
| `systemd.services.mullvad-exit-node.after` | `tailscaled.service`. |
| `systemd.timers.mullvad-exit-node.timerConfig.OnBootSec` | One minute after boot. `timerConfig.OnUnitActiveSec` repeats the run every 5 minutes after the last run, and `timers.mullvad-exit-node.wantedBy` is `timers.target`. |

The module adds two options:

- `nixlab.mullvadExitNode.countries` is the list of country codes in order of preference. The default is `[ "NL" ]`.
- `nixlab.mullvadExitNode.tunnelOnlyUsers` is the list of users that the kill switch covers. The default is empty, and then the module adds no table.

### What the script does

Each run reads `tailscale status --json` and does the first matching step:

1. **Tailscale is not `Running`.** On a fresh host that has not joined yet, it logs this and exits 0, so a deploy never fails.
2. **No Mullvad node is visible.** A Mullvad peer has `ExitNodeOption`, the tag `tag:mullvad-exit-node`, and a `Location`. With none, the device has no Mullvad grant. The script fails and says to grant the device in the Tailscale admin console.
3. **The current exit node is checked.** It must be a Mullvad node, online, and in an allowed country. These checks come first. Then the script asks `https://am.i.mullvad.net/json`, and there are three cases that it keeps apart:
   - Mullvad says `mullvad_exit_ip: true`. The node is healthy, and the script changes nothing.
   - Mullvad says `false`. The traffic does not leave through Mullvad, so the script rotates (step 4).
   - There is no usable answer: the request fails, times out, or the reply is not the expected JSON. This says nothing about the tunnel, so the script asks a second, unrelated HTTPS server, `https://www.cloudflare.com/cdn-cgi/trace`. If it answers, the tunnel works and only the checker is down. The script logs that, changes nothing, and exits 0. If neither answers, the tunnel is probably dead, and the script rotates.
4. **Otherwise it picks a node.** It takes the first country in the list that has an online Mullvad node other than the current one, then picks at random among that country's nodes with the highest `Priority`. It runs `tailscale set --exit-node=<ip> --exit-node-allow-lan-access=true`. If no country has one, it fails.

Two details come from Tailscale. `--exit-node` must get the peer's IP, because the bare host name of a Mullvad peer does not resolve, since its DNS suffix is not the tailnet's. `--exit-node-allow-lan-access=true` keeps LAN clients, such as SSH and a TV that plays from Jellyfin, able to reach the host.

## What the module does not set

- **No login and no Mullvad grant.** Join the tailnet by hand ([Tailscale](tailscale.md)). Grant the device the Mullvad add-on in the admin console.
- **No `services.tailscale.extraSetFlags`.** Its one-shot unit fails before the first login, and a failed unit can make deploy-rs roll back. The timer replaces it.
- **No port forwarding and no open torrent port.** Mullvad has none, so the host gets no incoming peers. That is a known limit.
- **No guard for an exit node set by hand.** If someone sets the VPS as the exit node, tunnel-only traffic leaves through the VPS until the next timer run, at most 5 minutes later. The kill switch checks the interface, not the exit node.
- **No DNS setting.** A tunnel-only user's name lookups must reach the resolver over loopback or `tailscale0`, or the rule rejects them. MagicDNS gives that, with the resolver at 100.100.100.100. Without MagicDNS, lookups from those users fail. What MagicDNS then asks upstream is a tailnet setting. After the first run, check that `tailscale dns status` shows no LAN resolver, or tracker names can reach the router or the ISP. [The nas page](../hosts/nas.md#first-run) says how.

## What depends on the exit node

- **[media-stack](media-stack.md).** It adds qBittorrent to `nixlab.mullvadExitNode.tunnelOnlyUsers`.
- **LAN access.** Because of `--exit-node-allow-lan-access=true`, hosts on the LAN still reach this host. Tailnet peers reach it over the tailnet as before.
- **The VM test.** `vm-test-nas` runs the real script with a fake `tailscale` and local TLS stand-ins for am.i.mullvad.net and the second check. It checks the cases above, and it proves that the rules block a tunnel-only user, over IPv4, IPv6, TCP, and UDP. The test VM has no tailnet and no internet, so nothing there proves that a real Mullvad node is reached.

## Common tasks

- To check the exit node, run `tailscale status` and look for `exit node` on a peer.
- To check the traffic, run `sudo -u qbittorrent curl -s https://am.i.mullvad.net/json`. It must say `"mullvad_exit_ip": true`. Any other user gets the same answer while the exit node is up.
- To run the selection now, run `sudo systemctl start mullvad-exit-node` and read `journalctl -u mullvad-exit-node`.
- To change the countries, set `nixlab.mullvadExitNode.countries` in the host module.
- To protect another user, add it to `nixlab.mullvadExitNode.tunnelOnlyUsers`, and give it a static uid.
- To see what the rule blocked, run `sudo nft list table inet nixlab-tunnel-only`. The `counter` shows the rejected packets.
