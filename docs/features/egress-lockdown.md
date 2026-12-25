# Egress lockdown

A host with this feature cannot start a connection to a private address, and it cannot start any IPv6 connection except over Tailscale. The `egress-lockdown` feature lives in `modules/networking/egress-lockdown.nix`. The `hermes-agent` host will use it. The agent has root on its own machine, and the rule stops it from calling the other devices on the home network by mistake.

## Why the host blocks private addresses

- **The router cannot isolate a client.** It has no guest network and no VLANs. The only control over what the agent reaches on the LAN is a rule on the agent's own machine.
- **It stops mistakes.** The agent's scans and calls to a LAN service fail. A rule on the host can be removed by root, so it does not stop an agent that sets out to get around it. Every deploy puts the rule back.
- **A separate feature.** A later host can reuse it.

## What the module sets

| Setting | Effect |
|---|---|
| `networking.nftables.enable = true` | Uses nftables. The NixOS firewall switches to nftables with it, and its table (`nixos-fw`) and this feature's table both apply. Tailscale detects nftables and adds its own rules next to them. |
| `networking.nftables.tables.egress-lockdown.content` | An `output` chain in an `inet` table, in this order. It accepts loopback, established or related traffic, and everything out of `tailscale0`. It accepts the IPv6 neighbour, router, and multicast-listener messages, and DHCPv6 (UDP port 546 to 547). Then it drops every other new IPv6 packet. It accepts DHCP (UDP port 68 to 67) and IGMP over IPv4, and it drops new traffic to `224.0.0.0/4` and `255.255.255.255`, and any other broadcast or multicast packet. It accepts DNS (TCP and UDP port 53) over IPv4. Last, it drops new traffic to `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, and `169.254.0.0/16`. Everything else is accepted. |
| `networking.nftables.tables.egress-lockdown.family` | `inet`, which covers IPv4 and IPv6. |

## What the module does not set

- **No address.** The rule names ranges, not devices. No LAN address is in the repo.
- **No block on the tailnet.** Everything out of `tailscale0` is accepted, over IPv4 (`100.64.0.0/10`) and over IPv6 (`fd7a:115c:a1e0::/48`). The tailnet policy limits it, outside the host. See [tailscale.md](tailscale.md).
- **No IPv6 to the internet.** A home network hands every device a global IPv6 address, so a drop on private ranges would not cover the LAN. The rule drops all new IPv6 instead, apart from `tailscale0`. The agent reaches the internet over IPv4 only. A service that has only an IPv6 address is out of reach.
- **No rule for incoming traffic.** The NixOS firewall handles that. Replies to a connection that came in are accepted, so SSH from the LAN keeps working.
- **No restriction of DNS to the router.** The rule names no device, and the router's address cannot go in a public repo. So TCP and UDP port 53 are open over IPv4 to every LAN host, not only the router. DHCP is narrower: UDP port 68 to port 67, over IPv4. An agent can talk to any LAN service on port 53.
- **No protection from root.** Root on the host can delete the table. The control that counts is off the host.

## What depends on the lockdown

- **Other LAN services on the host.** NTP from a router, or a call to a printer or to a NAS on the LAN, fails. Add an accept rule above the drop for anything that must work.
- **Tailscale direct paths.** A tailnet peer on the same LAN cannot connect directly. Tailscale uses a relay or a path through the router's NAT instead.
- **`vm-test-hermes`.** `vmTests.egress-lockdown` in `modules/networking/egress-lockdown.nix` starts a second machine on a `192.168.x` address. It gives the machines a global-style IPv6 address in `2001:db8::/32`. It checks that IPv4, link-local IPv6, and global-style IPv6 connections to the peer all fail, that loopback works, and that a connection out of `tailscale0` to a `fd7a:115c:a1e0::/48` address passes the table. Port 53 to the peer over IPv4 works, which shows the gap above, and over IPv6 it fails. A multicast packet is counted by the drop rule. Deleting the table lets the connections through, and reloading it blocks them again. The NixOS firewall table is still there.

## Common tasks

- To see the rule and its drop counters, run `sudo nft list table inet egress-lockdown`.
- To let one address through, add an `accept` rule before the drop rules in this file.
- To test on the host, run `curl --max-time 5 http://<lan address>/` from the agent's terminal. It must time out. Then check that DNS and DHCP still work, and that `curl -6` to a global IPv6 address, such as the router's or a PC's, fails.
