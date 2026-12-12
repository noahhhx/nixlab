{
  flake.modules.nixos.egress-lockdown = {
    # The NixOS firewall switches to nftables with this option. Its rules and
    # the table below are separate tables, and both apply.
    networking.nftables.enable = true;

    networking.nftables.tables.egress-lockdown = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;

          oifname "lo" accept
          ct state established,related accept

          # Tailscale's addresses are fd7a:115c:a1e0::/48 and 100.64.0.0/10. The
          # tailnet policy limits them, outside the host. The IPv6 drop below
          # would otherwise catch them, because that range is inside fc00::/7.
          oifname "tailscale0" accept

          # IPv6 needs these to find its neighbours and its router, and to join
          # the multicast groups that neighbour discovery uses.
          icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert, mld-listener-report, mld2-listener-report } accept
          meta nfproto ipv6 udp sport 546 udp dport 547 accept

          # No new IPv6 connection at all. A home network hands every device a
          # global address, so a drop on private ranges would miss them. The
          # agent reaches the internet over IPv4.
          meta nfproto ipv6 counter drop

          # The address lease from the router, and the IGMP that joining a group needs.
          meta nfproto ipv4 udp sport 68 udp dport 67 accept
          ip protocol igmp accept

          # No broadcast and no multicast, such as Wake-on-LAN, SSDP, and mDNS.
          ip daddr { 224.0.0.0/4, 255.255.255.255 } counter drop
          meta pkttype { broadcast, multicast } counter drop

          # Name resolution over IPv4, to any address. The router's address
          # cannot be named in this repo, so every LAN host's port 53 is open.
          meta nfproto ipv4 meta l4proto { tcp, udp } th dport 53 accept

          # No new connection to a private or link-local address.
          ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter drop
        }
      '';
    };
  };

  vmTests.egress-lockdown = ''
    import re

    peer.wait_for_unit("nginx.service")
    peer.wait_for_unit("fake-dns.service")
    peer.wait_for_open_port(80)
    peer.wait_for_open_port(53)
    machine.wait_for_unit("nftables.service")

    # The test network gives the peer an IPv4 address in 192.168.0.0/16, a link-local IPv6 address,
    # and a global-style IPv6 address in the documentation range, as a home network's router would.
    link_local = peer.succeed("ip -6 -o addr show dev eth1 scope link | awk '{print $4}' | cut -d/ -f1").strip()
    machine.wait_until_succeeds("test -z \"$(ip -6 addr show dev eth1 tentative)\"")
    peer.wait_until_succeeds("test -z \"$(ip -6 addr show dev eth1 tentative)\"")
    v4 = "curl -4 -sS --max-time 5 http://peer/"
    v6 = f"curl -6 -sS --max-time 5 'http://[{link_local}%25eth1]/'"
    v6_global = "curl -6 -sS --max-time 5 'http://[2001:db8::2]/'"

    def dropped(rule):
        out = machine.succeed("nft list chain inet egress-lockdown output")
        line = next(l for l in out.splitlines() if rule in l)
        found = re.search(r"packets (\d+)", line)
        assert found, line
        return int(found.group(1))

    # Private, link-local, and global IPv6 addresses are out of reach. Loopback is not.
    machine.fail(v4)
    machine.fail(v6)
    machine.fail(v6_global)
    machine.succeed("timeout 5 bash -c '</dev/tcp/127.0.0.1/22'")

    # Port 53 is open to every private IPv4 address, because the router's address is not in the repo.
    # The peer is not a router, and this shows the gap. Over IPv6 it is closed.
    machine.succeed("nc -4 -z -w 5 peer 53")
    machine.fail("nc -6 -z -w 5 2001:db8::2 53")

    # Multicast, such as mDNS, is dropped. The drop rule counts the packets, so its counter must rise.
    machine.succeed("ip route add 224.0.0.0/4 dev eth1")
    before = dropped("255.255.255.255")
    machine.execute("echo x > /dev/udp/224.0.0.0/5353")
    assert dropped("255.255.255.255") > before

    # Tailscale's IPv6 range is not caught by the IPv6 drop. Two counting rules sit in front of the drop,
    # one for the tailnet range and one for the global-style range. A connection out of tailscale0 never
    # reaches them, and no one answers it. A global-style connection reaches its rule.
    handle = machine.succeed("nft -a list chain inet egress-lockdown output | grep 'ipv6 counter' | sed 's/.*# handle //'").strip()
    machine.succeed(f"nft insert rule inet egress-lockdown output position {handle} ip6 daddr fd7a:115c:a1e0::/48 counter")
    machine.succeed(f"nft insert rule inet egress-lockdown output position {handle} ip6 daddr 2001:db8::/32 counter")
    machine.succeed("ip link show tailscale0 || ip link add tailscale0 type dummy")
    machine.succeed("ip link set tailscale0 up && ip -6 addr add fd7a:115c:a1e0::1/48 dev tailscale0")
    machine.succeed("ip -6 route get fd7a:115c:a1e0::5 | grep -q 'dev tailscale0'")
    machine.wait_until_succeeds("test -z \"$(ip -6 addr show dev tailscale0 tentative)\"")
    machine.fail("curl -6 -sS --max-time 3 'http://[fd7a:115c:a1e0::5]/'")
    assert dropped("fd7a:115c:a1e0::/48") == 0
    machine.fail(v6_global)
    assert dropped("2001:db8::/32") > 0

    # The table is what blocks them: without the table the connections work, and a reload brings the block back.
    machine.succeed("nft delete table inet egress-lockdown")
    machine.succeed(v4)
    machine.succeed(v6)
    machine.succeed(v6_global)
    machine.succeed("systemctl restart nftables.service")
    machine.fail(v4)
    machine.fail(v6)
    machine.fail(v6_global)

    # The firewall still runs next to the table.
    machine.succeed("nft list table inet nixos-fw")
  '';
}
