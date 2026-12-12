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

          # Name resolution, and the address lease from the router.
          meta l4proto { tcp, udp } th dport 53 accept
          udp dport { 67, 68, 546, 547 } accept

          # IPv6 needs these to find its neighbours and its router.
          icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept

          # No new connection to a private or link-local address.
          ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter drop
          ip6 daddr { fc00::/7, fe80::/10 } counter drop
        }
      '';
    };
  };

  vmTests.egress-lockdown = ''
    peer.wait_for_unit("nginx.service")
    peer.wait_for_unit("fake-dns.service")
    peer.wait_for_open_port(80)
    peer.wait_for_open_port(53)
    machine.wait_for_unit("nftables.service")

    # The test network gives the peer an IPv4 address in 192.168.0.0/16 and a link-local IPv6 address.
    link_local = peer.succeed("ip -6 -o addr show dev eth1 scope link | awk '{print $4}' | cut -d/ -f1").strip()
    v4 = "curl -4 -sS --max-time 5 http://peer/"
    v6 = f"curl -6 -sS --max-time 5 'http://[{link_local}%25eth1]/'"

    # Private and link-local addresses are out of reach. Loopback and the DNS port are not.
    machine.fail(v4)
    machine.fail(v6)
    machine.succeed("timeout 5 bash -c '</dev/tcp/127.0.0.1/22'")
    machine.succeed("nc -4 -z -w 5 peer 53")

    # The table is what blocks them: without the table both connections work, and a reload brings the block back.
    machine.succeed("nft delete table inet egress-lockdown")
    machine.succeed(v4)
    machine.succeed(v6)
    machine.succeed("systemctl restart nftables.service")
    machine.fail(v4)
    machine.fail(v6)

    # The firewall still runs next to the table, and the table lets the lease and name ports through.
    machine.succeed("nft list table inet nixos-fw")
    ruleset = machine.succeed("nft list table inet egress-lockdown")
    for port in ["67", "68", "546", "547"]:
        assert port in ruleset, ruleset
  '';
}
