# Egress lockdown

A host with this feature cannot start a connection to a private address. The `egress-lockdown` feature lives in `modules/networking/egress-lockdown.nix`. The `hermes-agent` host uses it. The agent has root on its own machine, and the rule stops it from calling the other devices on the home network by mistake.

## Why the host blocks private addresses

- **The router cannot isolate a client.** It has no guest network and no VLANs. The only control over what the agent reaches on the LAN is a rule on the agent's own machine.
- **It stops mistakes.** The agent's scans and calls to a LAN service fail. A rule on the host can be removed by root, so it does not stop an agent that sets out to get around it. Every deploy puts the rule back.
- **A separate feature.** A later host can reuse it.

## What the module sets

| Setting | Effect |
|---|---|
| `networking.nftables.enable = true` | Uses nftables. The NixOS firewall switches to nftables with it, and its table (`nixos-fw`) and this feature's table both apply. Tailscale detects nftables and adds its own rules next to them. |
| `networking.nftables.tables.egress-lockdown.content` | An `output` chain in an `inet` table. It accepts loopback and established or related traffic first. It accepts DNS (TCP and UDP port 53), DHCP (UDP ports 67 and 68), DHCPv6 (UDP ports 546 and 547), and the IPv6 neighbour and router messages. Then it drops new traffic to `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`, `fc00::/7`, and `fe80::/10`. Everything else is accepted. |
| `networking.nftables.tables.egress-lockdown.family` | `inet`, which covers IPv4 and IPv6. |

## What the module does not set

- **No address.** The rule names ranges, not devices. No LAN address is in the repo.
- **No block on the tailnet.** Tailscale's own address range is not blocked here. The tailnet policy limits it, outside the host. See [tailscale.md](tailscale.md).
- **No rule for incoming traffic.** The NixOS firewall handles that. Replies to a connection that came in are accepted, so SSH from the LAN keeps working.
- **No block on DNS or DHCP to a private address.** The router answers both from a private address.
- **No protection from root.** Root on the host can delete the table. The control that counts is off the host.

## What depends on the lockdown

- **Other LAN services on the host.** NTP from a router, or a call to a printer or to a NAS on the LAN, fails. Add an accept rule above the drop for anything that must work.
- **Tailscale direct paths.** A tailnet peer on the same LAN cannot connect directly. Tailscale uses a relay or a path through the router's NAT instead.
- **`vm-test-hermes`.** `vmTests.egress-lockdown` in `modules/networking/egress-lockdown.nix` starts a second machine on a `192.168.x` address. It checks that an IPv4 connection to it and a connection to its link-local IPv6 address both fail, and that loopback and TCP port 53 work. Deleting the table lets both through, and reloading it blocks them again. The NixOS firewall table is still there.

## Common tasks

- To see the rule and its drop counters, run `sudo nft list table inet egress-lockdown`.
- To let one address through, add an `accept` rule before the drop rules in this file.
- To test on the host, run `curl --max-time 5 http://<lan address>/` from the agent's terminal. It must time out. Then check that DNS and DHCP still work.
