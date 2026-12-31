# Installs the real nas host with disko into virtual disks, boots it, and
# checks its behaviour. This is disko's own install test, extended with
# assertions. It is not part of vm-test-server, because the nas host is not
# the server bundle.
{ config, ... }:
let
  nas = config.flake.nixosConfigurations.nas.extendModules {
    modules = [
      (
        { pkgs, ... }:
        {
          disko.tests = {
            # Test-only settings for the booted host. The test VM has no
            # internet, so a local TLS server stands in for am.i.mullvad.net.
            extraConfig = {
              security.pki.certificateFiles = [ "${fakeMullvadCert}/cert.pem" ];
              networking.hosts."127.0.0.1" = [
                "am.i.mullvad.net"
                "www.cloudflare.com"
              ];

              # disko's test VM has 1 GB of memory, and the apps need more.
              zramSwap = {
                enable = true;
                memoryPercent = 200;
              };
            };
            extraChecks = testScript pkgs;
          };
        }
      )
    ];
  };

  fakeMullvadCert =
    let
      inherit (config.flake.nixosConfigurations.nas) pkgs;
    in
    pkgs.runCommand "fake-mullvad-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
      mkdir $out
      openssl req -x509 -newkey rsa:2048 -nodes -days 36500 \
        -keyout $out/key.pem -out $out/cert.pem \
        -subj /CN=am.i.mullvad.net \
        -addext subjectAltName=DNS:am.i.mullvad.net,DNS:www.cloudflare.com
    '';

  testScript =
    pkgs:
    let
      # Answers https://am.i.mullvad.net/json with the body in /tmp/mullvad.json
      # and the status in /tmp/mullvad.status, and answers the second,
      # unrelated check with the status in /tmp/other.status. A missing status
      # file means 200.
      mullvadServer = pkgs.writeText "fake-mullvad.py" ''
        import http.server
        import os
        import ssl


        def status_of(path):
            return int(open(path).read()) if os.path.exists(path) else 200


        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.headers.get("Host", "").startswith("am.i.mullvad.net"):
                    status = status_of("/tmp/mullvad.status")
                    body = open("/tmp/mullvad.json", "rb").read()
                else:
                    status = status_of("/tmp/other.status")
                    body = b"ip=192.0.2.1\n"
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)


        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain("${fakeMullvadCert}/cert.pem", "${fakeMullvadCert}/key.pem")
        server = http.server.HTTPServer(("127.0.0.1", 443), Handler)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        server.serve_forever()
      '';

      # A UDP server on port argv[1] that answers any datagram with "pong", over
      # IPv4 and IPv6. The client sends one and exits 0 only when "pong" comes
      # back. Its optional third argument is the source address.
      udpServer = pkgs.writeText "udp-server.py" ''
        import socket
        import sys

        s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
        s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        s.bind(("::", int(sys.argv[1])))
        while True:
            _, peer = s.recvfrom(1024)
            s.sendto(b"pong", peer)
      '';
      udpClient = pkgs.writeText "udp-client.py" ''
        import socket
        import sys

        host, port = sys.argv[1], int(sys.argv[2])
        s = socket.socket(socket.AF_INET6 if ":" in host else socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(3)
        if len(sys.argv) > 3:
            s.bind((sys.argv[3], 0))
        try:
            s.connect((host, port))
            s.send(b"ping")
            sys.exit(0 if s.recv(16) == b"pong" else 1)
        except OSError:
            sys.exit(1)
      '';

      # A stand-in for Sonarr and Radarr, on port argv[1], with its files in the
      # directory argv[2]. It answers the queue and health calls from queue.json
      # and health.json, takes a DELETE, and writes every request to
      # requests.log. It accepts only the API key in the file key. While the
      # file hold exists, it does not answer.
      fakeArr = pkgs.writeText "fake-arr.py" ''
        import http.server
        import json
        import os
        import sys
        import time
        import urllib.parse

        port = int(sys.argv[1])
        root = sys.argv[2]


        def read(name, default):
            path = os.path.join(root, name)
            return open(path).read() if os.path.exists(path) else default


        class Handler(http.server.BaseHTTPRequestHandler):
            def reply(self, status, body):
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def handle_request(self):
                with open(os.path.join(root, "requests.log"), "a") as log:
                    log.write(f"{self.command} {self.path}\n")
                while os.path.exists(os.path.join(root, "hold")):
                    time.sleep(0.2)
                if self.headers.get("X-Api-Key") != read("key", "").strip():
                    return self.reply(401, {"error": "Unauthorized"})
                url = urllib.parse.urlparse(self.path)
                query = urllib.parse.parse_qs(url.query)
                records = json.loads(read("queue.json", "[]"))
                if self.command == "GET" and url.path == "/api/v3/health":
                    return self.reply(200, json.loads(read("health.json", "[]")))
                if self.command == "GET" and url.path == "/api/v3/queue":
                    # Records of an unknown series or movie only come on request.
                    unknown = any(v == ["true"] for k, v in query.items() if k.startswith("includeUnknown"))
                    shown = [r for r in records if unknown or not r.get("unknown")]
                    size = min(int(query["pageSize"][0]), int(read("page-cap", "1000")))
                    page = int(query["page"][0])
                    # Like the apps, an out-of-range page gives the last one.
                    page = min(page, max(1, -(-len(shown) // size)))
                    return self.reply(200, {"page": page, "pageSize": size, "totalRecords": len(shown), "records": shown[(page - 1) * size : page * size]})
                if self.command == "DELETE" and url.path.startswith("/api/v3/queue/"):
                    ident = int(url.path.rsplit("/", 1)[1])
                    hit = [r for r in records if r["id"] == ident]
                    if not hit:
                        return self.reply(404, {"error": "NotFound"})
                    # The app removes the whole download, whichever record named it.
                    kept = [r for r in records if r["downloadId"] != hit[0]["downloadId"]]
                    open(os.path.join(root, "queue.json"), "w").write(json.dumps(kept))
                    return self.reply(200, {})
                return self.reply(404, {"error": "NotFound"})

            do_GET = do_DELETE = handle_request

            def log_message(self, *args):
                pass


        http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
      '';

      # `tailscale status` prints /tmp/fake-ts/status.json, and `tailscale set`
      # appends its arguments to /tmp/fake-ts/set.log.
      fakeTailscale = pkgs.writeShellScriptBin "tailscale" ''
        case "$1" in
          status) cat /tmp/fake-ts/status.json ;;
          set) shift; echo "$@" >> /tmp/fake-ts/set.log ;;
          *) echo "fake tailscale: unexpected arguments: $*" >&2; exit 1 ;;
        esac
      '';
    in
    ''
      import json
      import re

      machine.wait_for_unit("multi-user.target")

      apps = ["jellyfin", "sonarr", "radarr", "prowlarr", "seerr", "flaresolverr", "qbittorrent", "bazarr"]
      data_apps = ["jellyfin", "sonarr", "radarr", "qbittorrent", "bazarr"]


      def device_of(mountpoint):
          return re.sub(r"\[.*\]", "", machine.succeed(f"findmnt -no SOURCE {mountpoint}").strip())


      def options_of(mountpoint):
          return machine.succeed(f"findmnt -no OPTIONS {mountpoint}").strip().split(",")


      # ---- the declared disk layout, installed by disko and booted

      for mountpoint in ["/", "/nix", "/var/lib", "/.snapshots", "/data", "/backup"]:
          fstype = machine.succeed(f"findmnt -no FSTYPE {mountpoint}").strip()
          assert fstype == "btrfs", (mountpoint, fstype)
          assert "noatime" in options_of(mountpoint), (mountpoint, options_of(mountpoint))
      assert machine.succeed("findmnt -no FSTYPE /boot").strip() == "vfat"

      for mountpoint, subvolume in [("/", "/rootfs"), ("/nix", "/nix"), ("/var/lib", "/var-lib"), ("/.snapshots", "/snapshots"), ("/data", "/data"), ("/backup", "/backup")]:
          assert f"subvol={subvolume}" in options_of(mountpoint), (mountpoint, options_of(mountpoint))
      for mountpoint in ["/", "/nix", "/var/lib", "/.snapshots"]:
          # btrfs reports the level as well: compress=zstd:3.
          assert any(o.startswith("compress=zstd") for o in options_of(mountpoint)), (mountpoint, options_of(mountpoint))

      # The SSD holds the system, and the HDD holds the data and the backups.
      assert device_of("/") == device_of("/var/lib") == device_of("/nix") == device_of("/.snapshots")
      assert device_of("/data") == device_of("/backup")
      assert device_of("/") != device_of("/data")

      # ---- every app unit is active and answers on its port

      for unit in apps:
          machine.wait_for_unit(f"{unit}.service")

      for name, url in [
          ("jellyfin", "http://localhost:8096/health"),
          ("sonarr", "http://localhost:8989/ping"),
          ("radarr", "http://localhost:7878/ping"),
          ("prowlarr", "http://localhost:9696/ping"),
          ("seerr", "http://localhost:5055/api/v1/status"),
          ("flaresolverr", "http://localhost:8191/"),
          ("qbittorrent", "http://localhost:8080/"),
          ("bazarr", "http://localhost:6767/api/system/ping"),
      ]:
          machine.wait_until_succeeds(f"curl -fsS --max-time 10 {url}", timeout=300)

      machine.succeed("systemctl is-active media-dirs.service")
      assert machine.succeed("stat -c '%a %U:%G' /data/media/movies /data/media/shows /data/downloads").split("\n")[:3] == ["2775 root:media"] * 3

      # ---- only Jellyfin and Seerr are open to the LAN
      #
      # A network namespace on a veth pair plays a LAN client. Its interface is
      # not trusted by the firewall.

      machine.succeed("ip netns add lan")
      machine.succeed("ip link add veth-host type veth peer name veth-lan")
      machine.succeed("ip link set veth-lan netns lan")
      machine.succeed("ip addr add 192.0.2.1/24 dev veth-host && ip link set veth-host up")
      machine.succeed("ip netns exec lan sh -c 'ip addr add 192.0.2.2/24 dev veth-lan && ip link set veth-lan up && ip link set lo up'")
      machine.succeed("ip -6 addr add 2001:db8:1::1/64 dev veth-host nodad")
      machine.succeed("ip netns exec lan ip -6 addr add 2001:db8:1::2/64 dev veth-lan nodad")

      # Jellyfin answers a LAN client. Its reply leaves with the LAN address, so
      # the kill switch does not touch it. Jellyfin listens on IPv4 only.
      machine.wait_until_succeeds("ip netns exec lan curl -fsS --max-time 10 http://192.0.2.1:8096/health", timeout=120)

      # The firewall refuses every other port. Whether it refused one is read
      # from a counter that the test adds at the end of the firewall's input
      # chain, where a SYN arrives only when no rule accepted it. A connection
      # that does not answer says nothing, because qBittorrent never answers a
      # LAN client, even with its port open: the kill switch rejects its
      # replies.
      def probe(port):
          """The number of SYNs to the port that the firewall let fall through."""
          comment = f"probe-{port}"
          out = machine.succeed("nft list chain inet nixos-fw input")
          if comment not in out:
              machine.succeed(f"nft add rule inet nixos-fw input tcp dport {port} tcp flags syn counter comment {comment}")
              out = machine.succeed("nft list chain inet nixos-fw input")
          line = [line for line in out.splitlines() if comment in line][0]
          match = re.search(r"counter packets (\d+)", line)
          assert match, line
          return int(match.group(1))

      def lan_refused(port):
          before = probe(port)
          machine.fail(f"ip netns exec lan curl -sS --max-time 3 http://192.0.2.1:{port}/")
          return probe(port) > before

      for port in [8989, 7878, 9696, 8191, 8080, 6767]:
          assert lan_refused(port), (port, machine.succeed("nft list chain inet nixos-fw input"))
      # Jellyfin's and Seerr's ports are open, so their SYNs do not fall through.
      for port, path in [(8096, "health"), (5055, "api/v1/status")]:
          before = probe(port)
          machine.succeed(f"ip netns exec lan curl -fsS --max-time 10 http://192.0.2.1:{port}/{path}")
          assert probe(port) == before, port

      # Open qBittorrent's port in the running ruleset. It still does not answer,
      # but the firewall no longer refuses it, and the counter shows that. The
      # next nftables restart takes the rule away again.
      machine.succeed("nft insert rule inet nixos-fw input-allow tcp dport 8080 accept")
      assert not lan_refused(8080)
      machine.succeed("systemctl restart nftables.service")
      machine.wait_for_unit("qbittorrent.service")
      assert lan_refused(8080)

      # ---- shared group, umask, and hardlinks

      def unit_property(unit, prop):
          return machine.succeed(f"systemctl show -p {prop} --value {unit}.service").strip()

      for unit in ["sonarr", "radarr", "qbittorrent", "bazarr"]:
          assert unit_property(unit, "Group") == "media", unit
          assert unit_property(unit, "UMask") == "0002", unit
          pid = unit_property(unit, "MainPID")
          assert re.search(r"Umask:\s+0002", machine.succeed(f"cat /proc/{pid}/status")), unit
      assert "media" in machine.succeed("id -nG jellyfin").split()
      assert machine.succeed("id -u qbittorrent").strip() == "1400"
      assert machine.succeed("getent group media").split(":")[2] == "1400"

      # A file that qBittorrent writes, with the unit's own user, group and
      # umask.
      machine.succeed(
          "systemd-run --wait --collect -p User=qbittorrent -p Group=media "
          f"-p UMask={unit_property('qbittorrent', 'UMask')} "
          "sh -c 'echo episode > /data/downloads/show.s01e01.mkv'"
      )
      assert machine.succeed("stat -c %U:%G:%a /data/downloads/show.s01e01.mkv").strip() == "qbittorrent:media:664"

      # Sonarr, with its own user and group, hardlinks it into the library.
      machine.succeed("runuser -u sonarr -- mkdir -p /data/media/shows/Show")
      machine.succeed("runuser -u sonarr -- ln /data/downloads/show.s01e01.mkv /data/media/shows/Show/s01e01.mkv")
      download_inode = machine.succeed("stat -c %i /data/downloads/show.s01e01.mkv").strip()
      library_inode = machine.succeed("stat -c %i /data/media/shows/Show/s01e01.mkv").strip()
      assert download_inode == library_inode
      assert machine.succeed("stat -c %h /data/media/shows/Show/s01e01.mkv").strip() == "2"
      # Radarr can write in its own folder, and Jellyfin can read the library.
      machine.succeed("runuser -u radarr -- mkdir -p /data/media/movies/Movie")
      machine.succeed("runuser -u jellyfin -- cat /data/media/shows/Show/s01e01.mkv")

      # ---- Jellyfin's hardware settings

      encoding = machine.succeed("cat /var/lib/jellyfin/config/encoding.xml")
      for expected in [
          "<HardwareAccelerationType>qsv</HardwareAccelerationType>",
          "<QsvDevice>/dev/dri/renderD128</QsvDevice>",
          "<EnableHardwareEncoding>true</EnableHardwareEncoding>",
          "<AllowHevcEncoding>true</AllowHevcEncoding>",
          "<AllowAv1Encoding>false</AllowAv1Encoding>",
          "<EnableThrottling>true</EnableThrottling>",
          "<EnableTonemapping>true</EnableTonemapping>",
          "<EnableIntelLowPowerH264HwEncoder>false</EnableIntelLowPowerH264HwEncoder>",
          "<EnableDecodingColorDepth10Hevc>true</EnableDecodingColorDepth10Hevc>",
      ]:
          assert expected in encoding, expected
      decoding = re.findall(r"<string>(.*?)</string>", encoding.split("<HardwareDecodingCodecs>")[1].split("</HardwareDecodingCodecs>")[0])
      assert sorted(decoding) == sorted(["av1", "h264", "hevc", "mpeg2", "vc1", "vp9"]), decoding
      # The file is forced on every start, so a dashboard edit does not stay.
      machine.succeed("sed -i 's|<AllowAv1Encoding>false|<AllowAv1Encoding>true|' /var/lib/jellyfin/config/encoding.xml")
      machine.succeed("systemctl restart jellyfin.service")
      machine.wait_until_succeeds("curl -fsS --max-time 10 http://localhost:8096/health", timeout=300)
      assert "<AllowAv1Encoding>false</AllowAv1Encoding>" in machine.succeed("cat /var/lib/jellyfin/config/encoding.xml")
      machine.succeed("ls /var/lib/jellyfin/config/encoding.xml.backup-*")

      # ---- the kill switch
      #
      # The LAN client's namespace serves a page over TCP and answers UDP, over
      # IPv4 and IPv6. A process that runs as qbittorrent must reach none of
      # them over the ordinary interface.

      python = "${pkgs.python3}/bin/python3"
      machine.succeed(f"systemd-run --unit=lan-http ip netns exec lan {python} -m http.server 8000 --bind :: --directory /tmp")
      machine.succeed(f"systemd-run --unit=lan-udp ip netns exec lan {python} ${udpServer} 9000")
      # A UDP server on the host, for loopback.
      machine.succeed(f"systemd-run --unit=host-udp {python} ${udpServer} 9001")
      machine.wait_until_succeeds("curl -fsS --max-time 3 http://192.0.2.2:8000/", timeout=30)
      machine.wait_until_succeeds(f"{python} ${udpClient} 192.0.2.2 9000", timeout=30)

      def as_user(user, cmd):
          return f"runuser -u {user} -- {cmd}"

      peers = {"v4": "192.0.2.2", "v6": "2001:db8:1::2"}

      def tcp(family, user, port=8000, host=None):
          host = host or peers[family]
          url = f"http://[{host}]:{port}/" if ":" in host else f"http://{host}:{port}/"
          return as_user(user, f"curl -fsS --max-time 5 -o /dev/null '{url}'")

      def udp(family, user, port=9000, host=None):
          return as_user(user, f"{python} ${udpClient} {host or peers[family]} {port}")

      probes = [(proto, family) for proto in (tcp, udp) for family in ("v4", "v6")]

      table = "inet nixlab-tunnel-only"

      def counter(rule):
          """The packet count of the rule in the table whose text has `rule`."""
          out = machine.succeed(f"nft list table {table}")
          lines = [line for line in out.splitlines() if rule in line]
          assert len(lines) == 1, (rule, out)
          match = re.search(r"counter packets (\d+)", lines[0])
          assert match, out
          return int(match.group(1))

      # Another user, and root, reach it over every protocol and family.
      for proto, family in probes:
          for user in ["noah", "sonarr", "root"]:
              machine.succeed(proto(family, user))

      # qBittorrent does not, and the counter of the uid rule shows that the
      # rule did it. The counter may move by itself, because qBittorrent is
      # running, so compare before and after.
      for proto, family in probes:
          before = counter("skuid")
          machine.fail(proto(family, "qbittorrent"))
          assert counter("skuid") > before, (proto.__name__, family, machine.succeed(f"nft list table {table}"))

      # Loopback works for it, over every protocol and family.
      machine.succeed(tcp("v4", "qbittorrent", port=8080, host="127.0.0.1"))
      machine.succeed(tcp("v6", "qbittorrent", port=8080, host="::1"))
      machine.succeed(udp("v4", "qbittorrent", port=9001, host="127.0.0.1"))
      machine.succeed(udp("v6", "qbittorrent", port=9001, host="::1"))

      # The stalled-downloads user is covered too. Without that, a dead tunnel
      # could look alive over the home connection.
      assert re.search(r"skuid \{[^}]*\b1401\b", machine.succeed(f"nft list table {table}"))
      assert machine.succeed("id -u stalled-downloads").strip() == "1401"
      for proto, family in probes:
          machine.fail(proto(family, "stalled-downloads"))
      machine.succeed(tcp("v4", "stalled-downloads", port=8080, host="127.0.0.1"))
      machine.succeed(udp("v6", "stalled-downloads", port=9001, host="::1"))

      # The second rule. Packets that have no owning socket have no uid, so the
      # uid rule cannot see them, but they still carry a tailnet source address.
      # Any user's packet with such a source over the ordinary interface is
      # rejected, and one over tailscale0 is not. The test sends them as noah,
      # who the uid rule does not match, so only the address rule can stop them.
      #
      # The addresses are the tailnet's own ranges, as the module's rule names
      # them: the first of 100.64.0.0/10 and an address of fd7a:115c:a1e0::/48.
      tailnet4 = "100.64.0.0"
      tailnet6 = "fd7a:115c:a1e0::9"
      machine.succeed(f"ip addr add {tailnet4}/32 dev lo")
      machine.succeed(f"ip -6 addr add {tailnet6}/128 dev lo nodad")
      machine.succeed(f"ip netns exec lan ip route add {tailnet4}/32 via 192.0.2.1")
      machine.succeed(f"ip netns exec lan ip -6 route add {tailnet6}/128 via 2001:db8:1::1")

      def from_tailnet(proto, family, user="noah"):
          """The probe, with the source address bound to a tailnet address."""
          source = tailnet4 if family == "v4" else tailnet6
          if proto is tcp:
              return tcp(family, user).replace("curl -fsS", f"curl -fsS --interface {source}")
          return udp(family, user) + f" {source}"

      for proto, family in probes:
          rule = "ip saddr" if family == "v4" else "ip6 saddr"
          before = counter(rule)
          machine.fail(from_tailnet(proto, family))
          assert counter(rule) > before, (proto.__name__, family, machine.succeed(f"nft list table {table}"))

      # Without the table, all of it works, so the table is what blocked it.
      machine.succeed(f"nft delete table {table}")
      for proto, family in probes:
          machine.succeed(proto(family, "qbittorrent"))
      for proto, family in probes:
          machine.succeed(from_tailnet(proto, family))

      # With the table back, it is blocked again. qBittorrent requires
      # nftables.service, so the restart brings it back too.
      machine.succeed("systemctl restart nftables.service")
      for proto, family in probes:
          machine.fail(proto(family, "qbittorrent"))
          machine.succeed(proto(family, "noah"))
      for proto, family in probes:
          machine.fail(from_tailnet(proto, family))
      machine.wait_for_unit("qbittorrent.service")

      # A device named tailscale0 is the one way out. tailscaled owns the real
      # one, so stop it and make a stand-in. Packets that leave over it pass,
      # also with a tailnet source address, as Tailscale's own do.
      machine.succeed("systemctl stop tailscaled.service")
      machine.succeed("ip link add tailscale0 type veth peer name veth-ts")
      machine.succeed("ip link set veth-ts netns lan")
      machine.succeed("ip addr add 198.51.100.1/24 dev tailscale0 && ip -6 addr add 2001:db8:2::1/64 dev tailscale0 nodad && ip link set tailscale0 up")
      machine.succeed("ip netns exec lan sh -c 'ip addr add 198.51.100.2/24 dev veth-ts && ip -6 addr add 2001:db8:2::2/64 dev veth-ts nodad && ip link set veth-ts up'")
      machine.succeed(f"ip netns exec lan ip route replace {tailnet4}/32 via 198.51.100.1")
      machine.succeed(f"ip netns exec lan ip -6 route replace {tailnet6}/128 via 2001:db8:2::1")
      ts_peers = {"v4": "198.51.100.2", "v6": "2001:db8:2::2"}
      machine.wait_until_succeeds(tcp("v4", "qbittorrent", host=ts_peers["v4"]), timeout=30)
      for user in ["qbittorrent", "noah"]:
          for proto, family in probes:
              host = ts_peers[family]
              plain = proto(family, user, host=host)
              machine.succeed(plain)
              source = tailnet4 if family == "v4" else tailnet6
              machine.succeed(plain.replace("curl -fsS", f"curl -fsS --interface {source}") if proto is tcp else plain + f" {source}")
      machine.succeed("ip link del tailscale0")
      machine.succeed("systemctl start tailscaled.service")
      machine.succeed("systemctl stop lan-http.service lan-udp.service host-udp.service")
      machine.succeed(f"ip addr del {tailnet4}/32 dev lo && ip -6 addr del {tailnet6}/128 dev lo")

      # Jellyfin still answers a LAN client.
      machine.wait_until_succeeds("ip netns exec lan curl -fsS --max-time 10 http://192.0.2.1:8096/health", timeout=120)

      # ---- qBittorrent does not run without the kill switch

      machine.wait_until_succeeds("curl -fsS --max-time 5 -o /dev/null http://localhost:8080/", timeout=120)
      # Stopping nftables.service stops qBittorrent too.
      machine.succeed("systemctl stop nftables.service")
      assert machine.succeed("systemctl is-active qbittorrent.service || true").strip() == "inactive"
      # With nftables.service failing, qBittorrent does not start.
      machine.succeed("mkdir -p /run/systemd/system/nftables.service.d")
      machine.succeed("printf '[Service]\\nExecStart=\\nExecStart=/run/current-system/sw/bin/false\\n' > /run/systemd/system/nftables.service.d/broken.conf")
      machine.succeed("systemctl daemon-reload")
      machine.fail("systemctl start nftables.service")
      rc, out = machine.execute("systemctl start qbittorrent.service 2>&1")
      assert rc != 0 and "dependency" in out, (rc, out)
      assert machine.succeed("systemctl is-active qbittorrent.service || true").strip() != "active"
      machine.fail("pgrep -u qbittorrent qbittorrent-nox")
      machine.fail("curl -sS --max-time 3 -o /dev/null http://localhost:8080/")
      # With nftables.service working again, it starts.
      machine.succeed("rm -r /run/systemd/system/nftables.service.d")
      machine.succeed("systemctl daemon-reload")
      machine.succeed("systemctl reset-failed")
      machine.succeed("systemctl start qbittorrent.service")
      assert machine.succeed("systemctl is-active nftables.service").strip() == "active"
      machine.wait_until_succeeds("curl -fsS --max-time 5 -o /dev/null http://localhost:8080/", timeout=120)

      # ---- picking the exit node, with a fake tailscale and a fake am.i.mullvad.net

      machine.succeed("mkdir -p /tmp/fake-ts")

      def start_fake_mullvad():
          machine.succeed("systemd-run --unit=fake-mullvad ${pkgs.python3}/bin/python3 ${mullvadServer}")
          machine.wait_until_succeeds("curl -sS --max-time 5 -o /dev/null https://am.i.mullvad.net/json", timeout=30)

      machine.succeed("echo '{}' > /tmp/mullvad.json")
      start_fake_mullvad()

      exe = machine.succeed("systemctl cat mullvad-exit-node.service | sed -n 's/^ExecStart=//p'").split()[0]
      assert machine.succeed("systemctl is-active mullvad-exit-node.timer").strip() == "active"

      vultr_ip = "198.51.100.10"

      def vultr(current=False):
          return {"HostName": "vultr", "TailscaleIPs": [vultr_ip], "ExitNodeOption": True, "Online": True, "ExitNode": current}

      def mullvad(host, ip, country, priority=0, online=True, current=False):
          return {
              "HostName": host,
              "TailscaleIPs": [ip],
              "ExitNodeOption": True,
              "Online": online,
              "ExitNode": current,
              "Tags": ["tag:mullvad-exit-node"],
              "Location": {"CountryCode": country, "Priority": priority},
          }

      def mullvad_says(is_mullvad):
          machine.succeed(f"echo '{json.dumps({'mullvad_exit_ip': is_mullvad})}' > /tmp/mullvad.json; rm -f /tmp/mullvad.status /tmp/other.status")

      def mullvad_gives(body, status=200, other=200):
          """am.i.mullvad.net answers with this body and status, the second check with `other`."""
          machine.succeed(f"printf '%s' {shlex.quote(body)} > /tmp/mullvad.json; echo {status} > /tmp/mullvad.status; echo {other} > /tmp/other.status")

      def run(countries, peers, state="Running"):
          status = {"BackendState": state, "Peer": {f"nodekey:{i}": peer for i, peer in enumerate(peers)}}
          machine.succeed(f"echo {shlex.quote(json.dumps(status))} > /tmp/fake-ts/status.json")
          machine.succeed("rm -f /tmp/fake-ts/set.log")
          rc, out = machine.execute(f"PATH=${fakeTailscale}/bin:$PATH {exe} {countries} 2>&1")
          log = machine.succeed("cat /tmp/fake-ts/set.log 2>/dev/null || true").strip()
          return rc, out, log

      def set_for(ip):
          return f"--exit-node={ip} --exit-node-allow-lan-access=true"

      mullvad_says(True)

      # A host that has not joined the tailnet yet is not an error.
      rc, out, log = run("NL", [vultr()], state="NeedsLogin")
      assert rc == 0 and log == "", (rc, out, log)
      # The real tailscaled has not joined either, so the real unit succeeds.
      machine.succeed("systemctl start mullvad-exit-node.service")
      assert "nothing to do yet" in machine.succeed("journalctl -u mullvad-exit-node.service --no-pager -o cat")

      # With only the VPS, there is no Mullvad node, and the script never sets the VPS.
      for peers in [[vultr()], [vultr(current=True)]]:
          rc, out, log = run("NL", peers)
          assert rc != 0 and log == "", (rc, out, log)
          assert "admin console" in out, out

      # The VPS is the current exit node and a Mullvad node is available: move to Mullvad.
      rc, out, log = run("NL", [vultr(current=True), mullvad("nl-ams-wg-201", "198.51.100.21", "NL")])
      assert rc == 0 and log == set_for("198.51.100.21"), (rc, out, log)
      assert vultr_ip not in log

      # A healthy Mullvad node stays.
      rc, out, log = run("NL", [vultr(), mullvad("nl-ams-wg-201", "198.51.100.21", "NL", current=True), mullvad("nl-ams-wg-202", "198.51.100.22", "NL")])
      assert rc == 0 and log == "", (rc, out, log)

      # A dead current node, which Mullvad says is not a Mullvad exit, rotates to another one.
      mullvad_says(False)
      rc, out, log = run("NL", [vultr(), mullvad("nl-ams-wg-201", "198.51.100.21", "NL", current=True), mullvad("nl-ams-wg-202", "198.51.100.22", "NL")])
      assert rc == 0 and log == set_for("198.51.100.22"), (rc, out, log)
      # With no other node, it cannot, and it does not pick the VPS.
      rc, out, log = run("NL", [vultr(), mullvad("nl-ams-wg-201", "198.51.100.21", "NL", current=True)])
      assert rc != 0 and log == "", (rc, out, log)
      mullvad_says(True)

      # Mullvad's checker gives no usable answer. That says nothing about the tunnel,
      # so the script asks a second, unrelated server. The three cases are kept apart.
      current = lambda: [vultr(), mullvad("nl-ams-wg-201", "198.51.100.21", "NL", current=True), mullvad("nl-ams-wg-202", "198.51.100.22", "NL")]
      unusable = {
          "a server error": ("", 503),
          "a page that is not JSON": ("<html>captcha</html>", 200),
          "JSON without the field": ('{"country": "Netherlands"}', 200),
          "JSON with a field that is not a boolean": ('{"mullvad_exit_ip": "yes"}', 200),
      }
      for name, (body, status) in unusable.items():
          # The second server answers: the tunnel works and only the checker is down. Nothing changes.
          mullvad_gives(body, status, other=200)
          rc, out, log = run("NL", current())
          assert rc == 0 and log == "" and "only the checker is down" in out, (name, rc, out, log)
          # Neither answers: the tunnel is probably dead, so it rotates.
          mullvad_gives(body, status, other=503)
          rc, out, log = run("NL", current())
          assert rc == 0 and log == set_for("198.51.100.22") and "probably dead" in out, (name, rc, out, log)
      # Nothing answers at all, not even a refused connection.
      machine.succeed("systemctl stop fake-mullvad.service")
      rc, out, log = run("NL", current())
      assert rc == 0 and log == set_for("198.51.100.22") and "probably dead" in out, (rc, out, log)
      # No answer is not a reason to rotate when there is nowhere to rotate to. It fails and sets nothing.
      rc, out, log = run("NL", [vultr(), mullvad("nl-ams-wg-201", "198.51.100.21", "NL", current=True)])
      assert rc != 0 and log == "", (rc, out, log)
      start_fake_mullvad()
      # The node checks come first. An offline current node rotates, whatever the checkers say.
      mullvad_gives("", 503, other=200)
      rc, out, log = run("NL", [mullvad("nl-ams-wg-201", "198.51.100.21", "NL", online=False, current=True), mullvad("nl-ams-wg-202", "198.51.100.22", "NL")])
      assert rc == 0 and log == set_for("198.51.100.22"), (rc, out, log)
      # An answer of false is not "no answer". It rotates, although the second server answers.
      mullvad_says(False)
      machine.succeed("echo 200 > /tmp/other.status")
      rc, out, log = run("NL", current())
      assert rc == 0 and log == set_for("198.51.100.22") and "does not leave through a Mullvad server" in out, (rc, out, log)
      mullvad_says(True)

      # A current node that is offline, or in a country that is not allowed, rotates, although Mullvad says it is fine.
      rc, out, log = run("NL", [mullvad("nl-ams-wg-201", "198.51.100.21", "NL", online=False, current=True), mullvad("nl-ams-wg-202", "198.51.100.22", "NL")])
      assert rc == 0 and log == set_for("198.51.100.22"), (rc, out, log)
      rc, out, log = run("NL", [mullvad("de-fra-wg-001", "198.51.100.31", "DE", current=True), mullvad("nl-ams-wg-202", "198.51.100.22", "NL")])
      assert rc == 0 and log == set_for("198.51.100.22"), (rc, out, log)

      # An offline node is never picked.
      rc, out, log = run("NL", [mullvad("nl-ams-wg-201", "198.51.100.21", "NL", online=False)])
      assert rc != 0 and log == "", (rc, out, log)

      # The order of the countries is honoured, and a country without a node is skipped.
      both = [mullvad("nl-ams-wg-201", "198.51.100.21", "NL"), mullvad("se-sto-wg-001", "198.51.100.41", "SE")]
      assert run("SE NL", both)[2] == set_for("198.51.100.41")
      assert run("NL SE", both)[2] == set_for("198.51.100.21")
      assert run("DE NL", both)[2] == set_for("198.51.100.21")
      assert run("se nl", both)[2] == set_for("198.51.100.41")

      # Among the nodes of the best country, only the highest priority is picked.
      ranked = [
          mullvad("se-sto-wg-001", "198.51.100.41", "SE", priority=100),
          mullvad("se-sto-wg-002", "198.51.100.42", "SE", priority=100),
          mullvad("se-got-wg-003", "198.51.100.43", "SE", priority=50),
      ]
      picked = {run("SE", ranked)[2] for _ in range(8)}
      assert picked <= {set_for("198.51.100.41"), set_for("198.51.100.42")}, picked

      # ---- the qBittorrent WebUI settings and password

      def journal_password():
          log = machine.succeed("journalctl -u qbittorrent.service --no-pager -o cat")
          return re.findall(r"for this session: (\S+)", log)[-1]

      def login(password, username="admin"):
          """The HTTP status of a login: 204 for a good password, 401 for a bad one."""
          return machine.succeed(
              f"curl -s -o /dev/null -w '%{{http_code}}' -c /tmp/qb.jar --max-time 10 --data-urlencode username={username} "
              f"--data-urlencode password={shlex.quote(password)} http://localhost:8080/api/v2/auth/login"
          ).strip()

      def preferences():
          return json.loads(machine.succeed("curl -fsS -b /tmp/qb.jar --max-time 10 http://localhost:8080/api/v2/app/preferences"))

      def restart_qbittorrent():
          machine.succeed("systemctl restart qbittorrent.service")
          machine.wait_until_succeeds("curl -fsS --max-time 5 -o /dev/null http://localhost:8080/", timeout=120)

      # Authentication is on, also for localhost.
      assert machine.succeed("curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/api/v2/app/version").strip() == "403"

      temporary = journal_password()
      assert login(temporary) == "204"
      prefs = preferences()
      declared = {
          "current_network_interface": "tailscale0",
          "current_interface_name": "tailscale0",
          "listen_port": 6881,
          "upnp": False,
          "lsd": False,
          "save_path": "/data/downloads",
          "temp_path_enabled": True,
          "temp_path": "/data/downloads/incomplete",
          "auto_tmm_enabled": True,
          "preallocate_all": True,
          "queueing_enabled": True,
          "max_active_downloads": 8,
          "max_active_uploads": 8,
          "max_active_torrents": 15,
          "dont_count_slow_torrents": True,
          "max_ratio_enabled": True,
          "max_ratio": 2,
          "max_seeding_time_enabled": True,
          "max_seeding_time": 240,
          "excluded_file_names_enabled": True,
          "web_ui_domain_list": "nas;localhost",
          "bypass_local_auth": False,
      }
      for key, value in declared.items():
          assert prefs[key] == value, (key, prefs[key], value)
      assert prefs["excluded_file_names"].split("\n") == ["*.exe", "*.scr", "*.bat", "*.cmd", "*.lnk", "*.zipx", "*.msi", "*.vbs", "*.js"], prefs["excluded_file_names"]

      # Set a password and change a declared setting in the WebUI.
      new_password = "correct-horse-battery-staple"
      machine.succeed(
          "curl -fsS -b /tmp/qb.jar --max-time 10 http://localhost:8080/api/v2/app/setPreferences "
          "--data-urlencode " + shlex.quote("json=" + json.dumps({"web_ui_password": new_password, "max_active_downloads": 99}))
      )
      assert preferences()["max_active_downloads"] == 99

      for _ in range(2):
          restart_qbittorrent()
          # The password survives, and the temporary one is gone.
          assert login(temporary) == "401"
          assert login(new_password) == "204"
          # The declared setting is applied again.
          prefs = preferences()
          assert prefs["max_active_downloads"] == 8, prefs["max_active_downloads"]
          assert prefs["web_ui_username"] == "admin"
          assert machine.succeed("grep -c '^Password_PBKDF2=' /var/lib/qBittorrent/qBittorrent/config/qBittorrent.conf").strip() == "1"

      # A config from an older qBittorrent has the login as WebUI\Username and
      # WebUI\Password_PBKDF2 under [Preferences]. After the unit
      # starts, the old password logs in, and no temporary one is made. The hash
      # is computed here the way qBittorrent does: PBKDF2-HMAC-SHA512, 100000
      # rounds, a 16 byte salt.
      import base64
      import hashlib

      old_password = "old-format-password"
      salt = bytes(range(16))
      digest = hashlib.pbkdf2_hmac("sha512", old_password.encode(), salt, 100000, 64)
      pbkdf2 = base64.b64encode(salt).decode() + ":" + base64.b64encode(digest).decode()
      old_conf = "\n".join([
          "[BitTorrent]",
          "Session\\DefaultSavePath=/downloads",
          "",
          "[Preferences]",
          "General\\Locale=en",
          "WebUI\\Username=olduser",
          f'WebUI\\Password_PBKDF2="@ByteArray({pbkdf2})"',
          "WebUI\\Port=8081",
          "",
      ])
      conf_dir = "/var/lib/qBittorrent/qBittorrent/config"
      machine.succeed("systemctl stop qbittorrent.service")
      started = int(machine.succeed("date +%s"))
      machine.succeed(f"rm -f {conf_dir}/webui-credentials")
      machine.succeed(f"printf '%s' {shlex.quote(old_conf)} > {conf_dir}/qBittorrent.conf && chown qbittorrent:media {conf_dir}/qBittorrent.conf")
      machine.succeed("systemctl start qbittorrent.service")
      machine.wait_until_succeeds("curl -fsS --max-time 5 -o /dev/null http://localhost:8080/", timeout=120)
      assert login("wrong-password", "olduser") == "401"
      assert login(old_password) == "401"
      assert login(old_password, "olduser") == "204"
      assert preferences()["web_ui_username"] == "olduser"
      # The module's settings replaced the old ones, and only the login stayed.
      assert preferences()["web_ui_port"] == 8080
      assert preferences()["max_active_downloads"] == 8
      assert preferences()["save_path"] == "/data/downloads"
      log = machine.succeed(f"journalctl -u qbittorrent.service --since @{started} --no-pager -o cat")
      assert "qBittorrent" in log and "for this session" not in log, log

      # ---- Recyclarr gets the API keys that the apps made
      #
      # The VM has no internet, so the sync itself fails when it fetches the
      # guide. The rendered config is what the test can check.

      machine.execute("systemctl start recyclarr.service")
      synced = json.loads(machine.succeed("cat /var/lib/recyclarr/config.yml"))
      for instance in [synced["radarr"]["movies"], synced["sonarr"]["shows"]]:
          url = f"{instance['base_url']}/api/v3/qualityprofile"
          machine.succeed(f"curl -fsS --max-time 10 -o /dev/null -H 'X-Api-Key: {instance['api_key']}' {url}")
          machine.fail(f"curl -fsS --max-time 10 -o /dev/null -H 'X-Api-Key: wrong' {url}")
      assert machine.succeed("stat -c '%a %U' /run/arr-keys").strip() == "700 root"
      machine.fail("runuser -u noah -- cat /var/lib/recyclarr/config.yml")

      # ---- Bazarr signs in to the real Sonarr and Radarr
      #
      # Bazarr asks Sonarr and Radarr for their versions with the keys that
      # arr-keys read from them. The apps refuse a key that is not theirs, so a
      # version in Bazarr's status shows that the keys work. Bazarr makes its
      # own key for its API.

      bazarr_key = machine.succeed("sed -n 's/^  apikey: //p' /var/lib/bazarr/config/config.yaml | head -1").strip()
      assert bazarr_key, machine.succeed("cat /var/lib/bazarr/config/config.yaml")
      machine.fail("curl -fsS --max-time 10 -o /dev/null http://localhost:6767/api/system/status")

      def bazarr_status():
          return json.loads(machine.succeed(f"curl -fsS --max-time 30 -H 'X-API-KEY: {bazarr_key}' http://localhost:6767/api/system/status"))["data"]

      def arr_version(app, port):
          return json.loads(machine.succeed(f"curl -fsS --max-time 10 -H 'X-Api-Key: {open_key(app)}' http://localhost:{port}/api/v3/system/status"))["version"]

      def open_key(app):
          return machine.succeed(f"cat /run/arr-keys/{app}").strip()

      status = bazarr_status()
      assert status["sonarr_version"] == arr_version("sonarr", 8989), status
      assert status["radarr_version"] == arr_version("radarr", 7878), status
      assert re.fullmatch(r"\d+(\.\d+)+", status["sonarr_version"]), status

      # The environment of the process holds the settings that the module
      # declares, and the web UI cannot undo them.
      pid = unit_property("bazarr", "MainPID")
      environ = machine.succeed(f"cat /proc/{pid}/environ").split("\0")
      for name, value in {
          "DYNACONF_general__use_sonarr": "@json true",
          "DYNACONF_general__use_radarr": "@json true",
          "DYNACONF_general__use_embedded_subs": "@json true",
          "DYNACONF_sonarr__port": "@json 8989",
          "DYNACONF_radarr__port": "@json 7878",
      }.items():
          assert f"{name}={value}" in environ, (name, [e for e in environ if e.startswith("DYNACONF")])
      # The keys reach the process through its environment. They are in neither
      # the unit file nor the store.
      unit_file = machine.succeed("systemctl cat bazarr.service")
      for app in ["sonarr", "radarr"]:
          assert open_key(app) not in unit_file, app
          assert any(e.startswith(f"DYNACONF_{app}__apikey=") for e in environ), app

      # The unit waits for the keys and for /data, and is not open to the LAN.
      for dependency in ["arr-keys.service", "media-dirs.service", "data.mount"]:
          assert dependency in unit_property("bazarr", "Requires").split(), dependency
          assert dependency in unit_property("bazarr", "After").split(), dependency

      # Bazarr writes a subtitle next to a video, in the sandbox of its unit,
      # and Jellyfin can read it. Sonarr made the folder and the video, with
      # its own umask, as it does for a new series.
      srt = "/data/media/shows/Subtitled/s01e01.en.forced.srt"
      machine.succeed("runuser -u sonarr -- sh -c 'umask 0002 && mkdir -p /data/media/shows/Subtitled && echo episode > /data/media/shows/Subtitled/s01e01.mkv'")
      machine.succeed(
          "systemd-run --wait --collect -p User=bazarr -p Group=media -p UMask=0002 "
          "-p PrivateUsers=true -p ProtectSystem=full "
          f"sh -c 'printf \"1\\n00:00:01,000 --> 00:00:02,000\\nHello\\n\" > {srt}'"
      )
      assert machine.succeed(f"stat -c %U:%G:%a {srt}").strip() == "bazarr:media:664"
      assert "Hello" in machine.succeed(f"runuser -u jellyfin -- cat {srt}")
      machine.succeed("rm -r /data/media/shows/Subtitled")

      # Only root reads the keys, and the unit's user cannot get them from the
      # run directory either.
      machine.fail("runuser -u noah -- cat /run/arr-keys/sonarr")
      machine.fail("runuser -u bazarr -- cat /run/arr-keys/sonarr")

      # ---- stalled-downloads removes a torrent that makes no progress
      #
      # The real unit runs against stand-ins for Sonarr and Radarr, which
      # record what they receive. The first run is against the real apps,
      # to show that the unit gets working keys from them.

      sd_exe = machine.succeed("systemctl cat stalled-downloads.service | sed -n 's/^ExecStart=//p'").split()[0]
      sd_state = "/var/lib/stalled-downloads/state.json"
      delete_query = "removeFromClient=true&blocklist=true&skipRedownload=false"
      assert machine.succeed("systemctl is-active stalled-downloads.timer").strip() == "active"
      assert "OnUnitActiveSec=30min" in machine.succeed("systemctl cat stalled-downloads.timer")
      assert "--strikes 12" in machine.succeed("systemctl cat stalled-downloads.service")

      def sd_run():
          """Run the unit once. Returns its exit status and what it logged."""
          # Runs that follow each other within seconds would hit the start
          # limit of this unit and of arr-keys.
          machine.execute("systemctl reset-failed")
          rc, _ = machine.execute("systemctl start stalled-downloads.service")
          invocation = machine.succeed("systemctl show -p InvocationID --value stalled-downloads.service").strip()
          machine.succeed("journalctl --sync")
          return rc, machine.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={invocation} --no-pager -o cat")

      def sd_runs(count):
          for _ in range(count):
              rc, log = sd_run()
              assert rc == 0, log

      def sd_state_of(app, download_id):
          return json.loads(machine.succeed(f"cat {sd_state}"))[app][download_id]

      real_keys = {
          app: machine.succeed(f"sed -n 's:.*<ApiKey>\\([^<]*\\)</ApiKey>.*:\\1:p' /var/lib/{app}/.config/{name}/config.xml").strip()
          for app, name in [("sonarr", "NzbDrone"), ("radarr", "Radarr")]
      }
      assert all(len(key) >= 16 for key in real_keys.values()), real_keys

      # The unit gets the apps' own keys. A key that is not theirs fails.
      rc, log = sd_run()
      assert rc == 0 and "sonarr:" in log and "radarr:" in log and "cannot ask the app" not in log, (rc, log)
      machine.succeed(f"{sd_exe} --state /tmp/sd-check.json --strikes 12 --app sonarr http://localhost:8989 /run/arr-keys/sonarr")
      rc, out = machine.execute(f"{sd_exe} --state /tmp/sd-check.json --strikes 12 --app sonarr http://localhost:8989 /run/arr-keys/radarr 2>&1")
      assert rc == 1 and "401" in out, (rc, out)

      # From here on, the stand-ins answer on the apps' ports.
      machine.succeed("systemctl stop sonarr.service radarr.service")

      def fake_start(app, port):
          machine.succeed(f"mkdir -p /tmp/fake-{app} && printf %s {real_keys[app]} > /tmp/fake-{app}/key")
          machine.succeed(f"systemd-run --unit=fake-{app} ${pkgs.python3}/bin/python3 ${fakeArr} {port} /tmp/fake-{app}")
          machine.wait_until_succeeds(f"test \"$(curl -s -o /dev/null -w '%{{http_code}}' http://localhost:{port}/api/v3/health)\" = 401", timeout=30)
          machine.succeed(f"rm -f /tmp/fake-{app}/requests.log")

      def fake_stop(app):
          machine.succeed(f"systemctl stop fake-{app}.service")

      fake_start("sonarr", 8989)
      fake_start("radarr", 7878)

      def item(download_id, ident, status="warning", state="downloading", size=1000, left=1000, message="The download is stalled with no connections", protocol="torrent", **extra):
          return {"id": ident, "downloadId": download_id, "title": f"Title of {download_id}", "protocol": protocol, "status": status, "trackedDownloadState": state, "size": size, "sizeleft": left, "errorMessage": message, "added": "2026-01-01T00:00:00Z", **extra}

      def set_queue(app, records):
          machine.succeed(f"printf %s {shlex.quote(json.dumps(records))} > /tmp/fake-{app}/queue.json")

      def get_queue(app):
          return json.loads(machine.succeed(f"cat /tmp/fake-{app}/queue.json"))

      def edit_item(app, ident, **fields):
          set_queue(app, [{**r, **fields} if r["id"] == ident else r for r in get_queue(app)])

      def requests(app, method):
          return [line for line in machine.succeed(f"cat /tmp/fake-{app}/requests.log 2>/dev/null || true").splitlines() if line.startswith(method + " ")]

      def deletes(app):
          return [line.removeprefix("DELETE /api/v3/queue/") for line in requests(app, "DELETE")]

      def sd_reset():
          machine.succeed(f"rm -f {sd_state}")
          for app in ["sonarr", "radarr"]:
              machine.succeed(f"rm -f /tmp/fake-{app}/requests.log /tmp/fake-{app}/health.json /tmp/fake-{app}/page-cap")
              set_queue(app, [])

      # -- Twelve strikes remove a torrent, and nothing else does. Every kind
      # of item that qBittorrent can report is in the queue.

      sd_reset()
      sonarr_queue = [
          item("AAAA", 1),
          *[item("PACK", ident) for ident in (11, 12, 13)],
          item("META", 21, status="queued", size=0, left=0, message="qBittorrent is downloading metadata"),
          item("QUEUED", 31, status="queued", message=None),
          item("PAUSED", 32, status="paused", message=None),
          item("DONE", 33, status="completed", state="importPending", left=0, message=None),
          item("IMPORTING", 34, status="completed", state="importing", left=0, message=None),
          item("USENET", 35, protocol="usenet"),
          item("SLOW", 36, status="downloading", size=100000, left=100000, message=None),
          item("UNKNOWN", 37, unknown=True),
          item("DISKFULL", 38, message="qBittorrent is reporting an error"),
          item("NOFILES", 39, message="qBittorrent is reporting missing files"),
          item("BYHAND", 40, added=None),
          item("HUGE", 42, status="downloading", size=300 * 2**30, left=300 * 2**30, message=None),
      ]
      set_queue("sonarr", sonarr_queue)
      set_queue("radarr", [item("MOVIE", 41, status="warning")])

      # The first run only sees the torrents. SLOW gains 0.4% of its size in
      # each run, so it passes 1% in every fourth run, and its strikes start over.
      for i in range(12):
          edit_item("sonarr", 36, sizeleft=100000 - 400 * i)
          # 768 MiB in 12 runs is far below 1% of HUGE, but it is progress.
          edit_item("sonarr", 42, sizeleft=300 * 2**30 - i * 64 * 2**20)
          sd_runs(1)
      assert deletes("sonarr") == [] and deletes("radarr") == [], (deletes("sonarr"), deletes("radarr"))
      assert sd_state_of("sonarr", "AAAA")["strikes"] == 11
      assert sd_state_of("sonarr", "SLOW")["strikes"] < 3

      edit_item("sonarr", 36, sizeleft=100000 - 400 * 12)
      edit_item("sonarr", 42, sizeleft=300 * 2**30 - 12 * 64 * 2**20)
      rc, log = sd_run()
      assert rc == 0, log
      sonarr_deletes = deletes("sonarr")
      # The season pack is one download with three records. One call removes it.
      assert len(sonarr_deletes) == 3 and len([d for d in sonarr_deletes if d.split("?")[0] in ("11", "12", "13")]) == 1, sonarr_deletes
      assert sorted(sonarr_deletes) == sorted(f"{ident}?{delete_query}" for ident in (1, 11, 21)), sonarr_deletes
      assert deletes("radarr") == [f"41?{delete_query}"], deletes("radarr")
      for line in [
          'sonarr: removed "Title of AAAA" after 12 strikes',
          'sonarr: removed "Title of PACK" after 12 strikes',
          'sonarr: removed "Title of META" after 12 strikes',
          'radarr: removed "Title of MOVIE" after 12 strikes',
      ]:
          assert line in log, (line, log)

      # What the apps got: no unknown items, and every page.
      assert any(r.startswith("GET /api/v3/queue?") and "includeUnknownSeriesItems=false" in r for r in requests("sonarr", "GET")), requests("sonarr", "GET")
      assert any(r.startswith("GET /api/v3/queue?") and "includeUnknownMovieItems=false" in r for r in requests("radarr", "GET")), requests("radarr", "GET")

      # The rest stays, and the removed ones are gone from the state. Another
      # run removes nothing more.
      sd_runs(2)
      assert len(deletes("sonarr")) == 3 and len(deletes("radarr")) == 1
      saved = json.loads(machine.succeed(f"cat {sd_state}"))
      assert sorted(saved["sonarr"]) == ["BYHAND", "DISKFULL", "DONE", "HUGE", "IMPORTING", "NOFILES", "PAUSED", "QUEUED", "SLOW"], saved
      assert saved["radarr"] == {}, saved
      for name in ["BYHAND", "DISKFULL", "DONE", "IMPORTING", "NOFILES", "PAUSED", "QUEUED"]:
          assert saved["sonarr"][name]["strikes"] == 0, (name, saved)

      # -- Progress starts the count over.

      sd_reset()
      set_queue("sonarr", [item("PROG", 1)])
      sd_runs(12)
      assert sd_state_of("sonarr", "PROG")["strikes"] == 11
      edit_item("sonarr", 1, sizeleft=980)
      sd_runs(1)
      assert sd_state_of("sonarr", "PROG") == {"size": 1000, "sizeleft": 980, "strikes": 0}
      sd_runs(11)
      assert deletes("sonarr") == [], deletes("sonarr")
      assert sd_state_of("sonarr", "PROG")["strikes"] == 11
      sd_runs(1)
      assert deletes("sonarr") == [f"1?{delete_query}"], deletes("sonarr")

      # -- A host fault and a wait in the queue keep the strikes as they are.

      sd_reset()
      set_queue("sonarr", [item("HELD", 1)])
      sd_runs(12)
      stalled = get_queue("sonarr")[0]
      for fields in [{"errorMessage": "qBittorrent is reporting an error"}, {"status": "queued", "errorMessage": None}]:
          set_queue("sonarr", [{**stalled, **fields}])
          sd_runs(2)
          assert deletes("sonarr") == [] and sd_state_of("sonarr", "HELD")["strikes"] == 11
      set_queue("sonarr", [stalled])
      sd_runs(1)
      assert deletes("sonarr") == [f"1?{delete_query}"], deletes("sonarr")

      # -- A damaged or missing state file means a start from zero.

      sd_reset()
      set_queue("sonarr", [item("DAMAGED", 1)])
      sd_runs(12)
      machine.succeed(f"echo '{{garbage' > {sd_state}")
      rc, log = sd_run()
      assert rc == 0 and "starting from zero" in log and deletes("sonarr") == [], (rc, log)
      assert sd_state_of("sonarr", "DAMAGED")["strikes"] == 0
      machine.succeed(f"rm {sd_state}")
      sd_runs(1)
      assert sd_state_of("sonarr", "DAMAGED")["strikes"] == 0 and deletes("sonarr") == []

      # -- More records than one page hold.

      sd_reset()
      machine.succeed("echo 2 > /tmp/fake-sonarr/page-cap")
      set_queue("sonarr", [item(f"PAGE{i}", i) for i in range(1, 8)])
      sd_runs(1)
      assert len(json.loads(machine.succeed(f"cat {sd_state}"))["sonarr"]) == 7
      assert len([r for r in requests("sonarr", "GET") if "/queue?" in r]) == 4, requests("sonarr", "GET")

      # -- A dead tunnel adds no strike and removes nothing. The same torrent is
      # removed once the tunnel works, so the outage did not count.

      sd_reset()
      set_queue("sonarr", [item("TUNNEL", 1)])
      sd_runs(12)
      assert sd_state_of("sonarr", "TUNNEL")["strikes"] == 11
      saved = machine.succeed(f"cat {sd_state}")
      asked = machine.succeed("cat /tmp/fake-sonarr/requests.log")

      def tunnel_stays_down(runs):
          for _ in range(runs):
              rc, log = sd_run()
              assert rc == 0 and "the tunnel does not work" in log, (rc, log)
          assert machine.succeed(f"cat {sd_state}") == saved
          assert deletes("sonarr") == [] and machine.succeed("cat /tmp/fake-sonarr/requests.log") == asked

      # Both servers answer with an error.
      mullvad_gives("", 503, other=503)
      tunnel_stays_down(3)
      # Neither answers at all.
      machine.succeed("systemctl stop fake-mullvad.service")
      tunnel_stays_down(2)
      # The first server is down, and the second one answers. The tunnel works.
      start_fake_mullvad()
      mullvad_gives("", 503, other=200)
      sd_runs(1)
      assert deletes("sonarr") == [f"1?{delete_query}"], deletes("sonarr")
      mullvad_says(True)

      # Without the kill switch, the unit does not run at all.
      set_queue("sonarr", [item("NOSWITCH", 1)])
      machine.succeed("systemctl stop nftables.service")
      machine.succeed("mkdir -p /run/systemd/system/nftables.service.d")
      machine.succeed("printf '[Service]\\nExecStart=\\nExecStart=/run/current-system/sw/bin/false\\n' > /run/systemd/system/nftables.service.d/broken.conf")
      machine.succeed("systemctl daemon-reload")
      machine.succeed("rm -f /tmp/fake-sonarr/requests.log")
      rc, out = machine.execute("systemctl start stalled-downloads.service 2>&1")
      assert rc != 0 and "dependency" in out, (rc, out)
      assert machine.succeed("cat /tmp/fake-sonarr/requests.log 2>/dev/null || true") == ""
      machine.succeed("rm -r /run/systemd/system/nftables.service.d")
      machine.succeed("systemctl daemon-reload")
      machine.succeed("systemctl reset-failed")
      machine.succeed("systemctl start nftables.service qbittorrent.service")

      # -- One app that does not answer does not stop the other.

      sd_reset()
      set_queue("sonarr", [item("SHOW", 1)])
      set_queue("radarr", [item("MOVIE", 2)])
      sd_runs(12)
      fake_stop("sonarr")
      rc, log = sd_run()
      assert rc != 0 and "sonarr: no change, cannot ask the app" in log, (rc, log)
      assert deletes("radarr") == [f"2?{delete_query}"], deletes("radarr")
      # Sonarr's strikes are as they were, so the next run removes its torrent.
      assert sd_state_of("sonarr", "SHOW")["strikes"] == 11
      fake_start("sonarr", 8989)
      sd_runs(1)
      assert deletes("sonarr") == [f"1?{delete_query}"], deletes("sonarr")

      # -- A download client that the app reports as unavailable adds no strike.

      sd_reset()
      set_queue("sonarr", [item("CLIENT", 1)])
      sd_runs(12)
      saved = machine.succeed(f"cat {sd_state}")
      unavailable = {"source": "DownloadClientStatusCheck", "type": "error", "message": "All download clients are unavailable due to failures"}
      machine.succeed(f"printf %s {shlex.quote(json.dumps([unavailable]))} > /tmp/fake-sonarr/health.json")
      rc, log = sd_run()
      assert rc == 0 and "the download client is unavailable" in log, (rc, log)
      assert machine.succeed(f"cat {sd_state}") == saved and deletes("sonarr") == []
      # The queue can say it too, with a release that waits for a client.
      machine.succeed("echo '[]' > /tmp/fake-sonarr/health.json")
      waiting = item("WAITING", 2, status="downloadClientUnavailable", state=None, downloadId=None)
      set_queue("sonarr", [item("CLIENT", 1), waiting])
      rc, log = sd_run()
      assert rc == 0 and "the download client is unavailable" in log, (rc, log)
      assert machine.succeed(f"cat {sd_state}") == saved and deletes("sonarr") == []
      set_queue("sonarr", [item("CLIENT", 1)])
      sd_runs(1)
      assert deletes("sonarr") == [f"1?{delete_query}"], deletes("sonarr")

      # -- The keys. The unit's process holds them in neither its command line
      # nor anything that another user can read, and the unit file has none.

      sd_reset()
      set_queue("sonarr", [item("KEYS", 1)])
      machine.succeed("touch /tmp/fake-sonarr/hold")
      machine.succeed("systemctl reset-failed; systemctl start --no-block stalled-downloads.service")
      machine.wait_until_succeeds("grep -q 'GET /api/v3/health' /tmp/fake-sonarr/requests.log", timeout=30)
      pid = unit_property("stalled-downloads", "MainPID")
      assert machine.succeed(f"stat -c %U /proc/{pid}").strip() == "stalled-downloads"
      cmdline = machine.succeed(f"cat /proc/{pid}/cmdline")
      credentials = "/run/credentials/stalled-downloads.service"
      for app, key in real_keys.items():
          assert key not in cmdline and key not in machine.succeed("systemctl cat stalled-downloads.service"), app
          assert machine.succeed(f"cat {credentials}/{app}") == key
          # The files give nothing to others. The unit's user reads them through an ACL.
          mode = machine.succeed(f"stat -c %a {credentials}/{app}").strip()
          assert mode.endswith("0"), mode
          machine.fail(f"runuser -u noah -- cat {credentials}/{app}")
          machine.fail(f"runuser -u noah -- cat /run/arr-keys/{app}")
      machine.fail(f"runuser -u noah -- ls {credentials}")
      machine.fail("runuser -u noah -- ls /run/arr-keys")
      machine.succeed("rm /tmp/fake-sonarr/hold")
      machine.wait_until_succeeds("test \"$(systemctl is-active stalled-downloads.service)\" = inactive", timeout=60)

      # The real apps are back.
      fake_stop("sonarr")
      fake_stop("radarr")
      machine.succeed("systemctl start sonarr.service radarr.service")
      for url in ["http://localhost:8989/ping", "http://localhost:7878/ping"]:
          machine.wait_until_succeeds(f"curl -fsS --max-time 10 {url}", timeout=300)

      # ---- a backup snapshot of /var/lib on the HDD

      machine.succeed("echo one > /var/lib/nas-test-one")
      machine.succeed("systemctl start btrbk-nas.service")
      machine.succeed("echo two > /var/lib/nas-test-two")
      machine.succeed("systemctl start btrbk-nas.service")

      snapshots = sorted(machine.succeed("ls /.snapshots").split())
      backups = sorted(b for b in machine.succeed("ls /backup").split() if b.startswith("var-lib."))
      assert len(snapshots) == 2 and all(s.startswith("var-lib.") for s in snapshots), snapshots
      assert len(backups) == 2 and all(b.startswith("var-lib.") for b in backups), backups
      machine.succeed(f"test -f /backup/{backups[0]}/nas-test-one")
      machine.fail(f"test -e /backup/{backups[0]}/nas-test-two")
      machine.succeed(f"test -f /backup/{backups[1]}/nas-test-one && test -f /backup/{backups[1]}/nas-test-two")
      # Both are read-only, and the second was sent incrementally.
      for path in [f"/.snapshots/{snapshots[1]}", f"/backup/{backups[1]}"]:
          machine.succeed(f"btrfs property get -ts {path} ro | grep -q true")
      # btrbk marks the first copy as complete and the second as incremental.
      log = machine.succeed("journalctl -u btrbk-nas.service --no-pager -o cat")
      assert log.count("*** /backup/var-lib.") == 1 and log.count(">>> /backup/var-lib.") == 1, log
      assert device_of("/backup") != device_of("/.snapshots")

      # ---- Samba shares /data/files and /data/media over SMB

      smbclient = "${pkgs.samba}/bin/smbclient"
      smb_password = "smb-test-only-password"
      files_backups = lambda: sorted(b for b in machine.succeed("ls /backup").split() if b.startswith("files."))
      machine.wait_for_unit("samba-smbd.service")
      # No password is set until now, and none is in the repo.
      machine.fail(f"{smbclient} //127.0.0.1/files -U noah%{smb_password} -c ls")
      machine.succeed(f"printf '%s\\n%s\\n' {smb_password} {smb_password} | smbpasswd -s -a noah")

      def smb(share, command, user="noah", password=smb_password):
          """Run an smbclient command. Returns its exit status and output."""
          login = "-N" if user is None else "-U " + shlex.quote(f"{user}%{password}")
          return machine.execute(f"{smbclient} //127.0.0.1/{share} {login} -c {shlex.quote(command)} 2>&1")

      def smb_ok(share, command):
          rc, out = smb(share, command)
          assert rc == 0 and "NT_STATUS" not in out, (share, command, rc, out)

      # Noah puts, gets and deletes in files, and owns what he put.
      machine.succeed("echo hello > /tmp/smb-put.txt")
      smb_ok("files", "put /tmp/smb-put.txt put.txt")
      assert machine.succeed("stat -c %U:%G:%a /data/files/put.txt").strip().startswith("noah:")
      smb_ok("files", "get put.txt /tmp/smb-get.txt")
      assert machine.succeed("cat /tmp/smb-get.txt").strip() == "hello"
      smb_ok("files", "del put.txt")
      machine.fail("test -e /data/files/put.txt")

      # Noah reads media and cannot write or delete there.
      machine.succeed("echo library > /data/media/smb-test.txt && chmod 644 /data/media/smb-test.txt")
      smb_ok("media", "get smb-test.txt /tmp/smb-media.txt")
      assert machine.succeed("cat /tmp/smb-media.txt").strip() == "library"
      for command in ["put /tmp/smb-put.txt put.txt", "del smb-test.txt", "mkdir newdir"]:
          rc, out = smb("media", command)
          # smbclient may exit 0 after a refused command, so the output decides.
          assert "NT_STATUS" in out, (command, rc, out)
      machine.fail("test -e /data/media/put.txt || test -e /data/media/newdir")
      machine.succeed("test -e /data/media/smb-test.txt")
      machine.succeed("rm /data/media/smb-test.txt")

      # No guest, and no wrong password.
      for share in ["files", "media"]:
          for user, password in [(None, ""), ("guest", ""), ("noah", "wrong"), ("nobody", smb_password), ("root", smb_password)]:
              rc, out = smb(share, "ls", user, password)
              assert rc != 0 and "NT_STATUS" in out, (share, user, rc, out)

      # SMB is closed to the LAN. The firewall trusts only tailscale0.
      assert lan_refused(445)

      # /data/files is a subvolume. Running the unit again keeps what is in it.
      machine.succeed("btrfs subvolume show /data/files")
      assert machine.succeed("stat -c %U:%G:%a /data/files").strip() == "noah:users:700"
      smb_ok("files", "put /tmp/smb-put.txt keep.txt")
      machine.succeed("systemctl restart samba-files-dir.service")
      assert machine.succeed("cat /data/files/keep.txt").strip() == "hello"
      machine.succeed("btrfs subvolume show /data/files")

      # A plain directory in its place is not replaced, and the unit fails with a reason.
      machine.succeed("systemctl stop samba-smbd.service")
      machine.succeed("mv /data/files /data/files.aside && mkdir /data/files && echo precious > /data/files/plain.txt")
      rc, out = machine.execute("systemctl restart samba-files-dir.service 2>&1")
      assert rc != 0, out
      assert "is not a btrfs subvolume" in machine.succeed("journalctl -u samba-files-dir.service --no-pager -o cat")
      assert machine.succeed("cat /data/files/plain.txt").strip() == "precious"
      machine.fail("systemctl start samba-smbd.service")
      machine.succeed("rm -r /data/files && mv /data/files.aside /data/files")
      machine.succeed("systemctl reset-failed; systemctl restart samba-files-dir.service; systemctl start samba-smbd.service")
      assert machine.succeed("cat /data/files/keep.txt").strip() == "hello"

      # btrbk snapshots it read-only, and the snapshot holds a file that is deleted later.
      before = files_backups()
      machine.succeed("systemctl start btrbk-nas.service")
      after = files_backups()
      assert len(after) == len(before) + 1, (before, after)
      snapshot = "/backup/" + after[-1]
      machine.succeed(f"btrfs property get -ts {snapshot} ro | grep -q true")
      machine.fail(f"touch {snapshot}/nope")
      smb_ok("files", "del keep.txt")
      machine.fail("test -e /data/files/keep.txt")
      assert machine.succeed(f"cat {snapshot}/keep.txt").strip() == "hello"
      # The snapshots hold no media, and the backup of /var/lib is as before.
      machine.fail(f"test -e {snapshot}/media")
      assert len([b for b in machine.succeed("ls /backup").split() if b.startswith("var-lib.")]) == 3
      assert not [b for b in machine.succeed("ls /.snapshots").split() if not b.startswith("var-lib.")]

      # ---- a missing /data stops the apps, and nothing lands on the SSD

      machine.succeed("systemctl stop data.mount")
      for unit in data_apps + ["media-dirs"]:
          assert machine.succeed(f"systemctl is-active {unit}.service || true").strip() == "inactive", unit
      machine.succeed("test -z \"$(ls -A /data)\"")
      for unit in ["samba-smbd", "samba-files-dir"]:
          assert machine.succeed(f"systemctl is-active {unit}.service || true").strip() == "inactive", unit
      machine.succeed("echo three > /var/lib/nas-test-three")
      # The nightly run still backs up /var/lib, although /data/files is not there.
      # It may report the missing subvolume, and it writes nothing under /data.
      count = lambda: len([b for b in machine.succeed("ls /backup").split() if b.startswith("var-lib.")])
      machine.execute("systemctl start btrbk-nas.service")
      assert count() == 4, machine.succeed("ls /backup; journalctl -u btrbk-nas.service --no-pager -o cat | tail -30")
      machine.succeed("test -z \"$(ls -A /data)\"")

      # A mount that fails, as it does when the drive is missing, keeps the apps
      # from starting, and nothing is written.
      machine.succeed("mkdir -p /run/systemd/system/data.mount.d")
      machine.succeed("printf '[Mount]\\nOptions=noatime,subvol=/missing\\n' > /run/systemd/system/data.mount.d/broken.conf")
      machine.succeed("systemctl daemon-reload")
      for unit in data_apps:
          machine.fail(f"systemctl start {unit}.service")
      machine.fail("systemctl start media-dirs.service")
      machine.fail("systemctl start samba-files-dir.service")
      machine.fail("systemctl start samba-smbd.service")
      machine.fail("findmnt /data")
      machine.succeed("test -z \"$(ls -A /data)\"")

      # When the drive is back, the apps come back.
      machine.succeed("rm -r /run/systemd/system/data.mount.d")
      machine.succeed("systemctl daemon-reload")
      # The failed attempts have used up the mount's start limit.
      machine.succeed("systemctl reset-failed")
      machine.succeed("systemctl start " + " ".join(f"{unit}.service" for unit in data_apps))
      assert machine.succeed("findmnt -no FSTYPE /data").strip() == "btrfs"
      machine.succeed("test -d /data/media/shows/Show")
      machine.succeed("systemctl start samba-smbd.service")
      machine.succeed("btrfs subvolume show /data/files")
    '';
in
{
  perSystem.checks.vm-test-nas = nas.config.system.build.installTest;
}
