{
  flake.modules.nixos.mullvad-exit-node =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.nixlab.mullvadExitNode;

      uidOf = user: config.users.users.${user}.uid;

      # A second, unrelated HTTPS server. It answers when the tunnel works,
      # whether or not am.i.mullvad.net does.
      otherCheck = "https://www.cloudflare.com/cdn-cgi/trace";

      # Tailscale's own "auto:any" is no use here. It prefers a node that has a
      # DERP home over every Mullvad node, which has none, so it can pick another
      # exit node. This script picks a Mullvad node by itself and checks the choice.
      select = pkgs.writeShellApplication {
        name = "mullvad-exit-node";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.curl
          pkgs.jq
        ];
        # tailscale is on the unit's path, not here, so a test can put a fake
        # in front of it.
        text = ''
          if [ "$#" -eq 0 ]; then
            echo "usage: mullvad-exit-node COUNTRY_CODE..." >&2
            exit 2
          fi
          mullvad_check=https://am.i.mullvad.net/json
          other_check=${otherCheck}
          countries=("''${@^^}")
          countries_json=$(jq -nc '$ARGS.positional' --args "''${countries[@]}")

          status=$(tailscale status --json)

          state=$(jq -r '.BackendState' <<<"$status")
          if [ "$state" != Running ]; then
            echo "tailscale is $state, so there is nothing to do yet. Join the tailnet first."
            exit 0
          fi

          nodes=$(jq -c '
            [ (.Peer // {})[]
              | select(.ExitNodeOption == true and ((.Tags // []) | index("tag:mullvad-exit-node")))
              | {
                  ip: .TailscaleIPs[0],
                  host: .HostName,
                  online: (.Online == true),
                  country: ((.Location.CountryCode // "") | ascii_upcase),
                  priority: (.Location.Priority // 0)
                } ]' <<<"$status")

          if [ "$(jq length <<<"$nodes")" -eq 0 ]; then
            echo "no Mullvad exit node is visible to this device. Grant the device the Mullvad add-on in the Tailscale admin console." >&2
            exit 1
          fi

          current=$(jq -r '[(.Peer // {})[] | select(.ExitNode == true)] | first | .TailscaleIPs[0] // empty' <<<"$status")

          # Ask Mullvad whether the traffic leaves through a Mullvad server.
          # The answer is true, false, or unknown. Unknown is no answer at all:
          # the request failed, or the reply is not the JSON that we expect.
          mullvad_says() {
            local body
            body=$(curl -fsS --max-time 20 --retry 2 "$mullvad_check" 2>/dev/null) || { echo unknown; return; }
            jq -r 'if (.mullvad_exit_ip | type) == "boolean" then (.mullvad_exit_ip | tostring) else "unknown" end' <<<"$body" 2>/dev/null || echo unknown
          }

          # The current node is healthy when it is a Mullvad node that is online
          # and in an allowed country, and Mullvad itself says that the traffic
          # leaves through a Mullvad server. These node checks come first.
          if [ -n "$current" ] \
            && jq -e --arg ip "$current" --argjson countries "$countries_json" \
              'any(.[]; .ip == $ip and .online and (.country | IN($countries[])))' <<<"$nodes" >/dev/null; then
            case $(mullvad_says) in
              true)
                echo "exit node $current is a healthy Mullvad node. Nothing to change."
                exit 0
                ;;
              false)
                echo "Mullvad says that the traffic does not leave through a Mullvad server. Rotating."
                ;;
              *)
                # No answer says nothing about the tunnel. Ask an unrelated
                # server. If it answers, the traffic gets out, and only the
                # checker is down. If it does not, the tunnel is probably dead.
                if curl -fsS --max-time 20 --retry 2 -o /dev/null "$other_check"; then
                  echo "am.i.mullvad.net gives no usable answer, but $other_check answers, so the tunnel works and only the checker is down. Nothing to change."
                  exit 0
                fi
                echo "Neither am.i.mullvad.net nor $other_check answers. The tunnel is probably dead. Rotating."
                ;;
            esac
          fi

          pick=""
          for country in "''${countries[@]}"; do
            pick=$(jq -r --arg country "$country" --arg current "$current" '
              [ .[] | select(.online and .country == $country and .ip != $current) ]
              | (map(.priority) | max) as $best
              | .[] | select(.priority == $best) | .ip' <<<"$nodes" | shuf -n 1)
            if [ -n "$pick" ]; then break; fi
          done

          if [ -z "$pick" ]; then
            echo "no online Mullvad exit node in ''${countries[*]}, other than the current one." >&2
            exit 1
          fi

          echo "switching the exit node from ''${current:-none} to $pick"
          tailscale set --exit-node="$pick" --exit-node-allow-lan-access=true
        '';
      };
    in
    {
      # The media-stack feature imports this module too. The key lets the
      # module system load it once.
      key = "nixlab-mullvad-exit-node";

      options.nixlab.mullvadExitNode = {
        countries = lib.mkOption {
          type = lib.types.listOf (lib.types.strMatching "[A-Z]{2}");
          default = [ "NL" ];
          description = "Country codes of the Mullvad exit nodes to use, in order of preference. The first country that has an online node wins.";
        };

        tunnelOnlyUsers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Users whose traffic may leave the host only through `tailscale0` or loopback. Each needs a static uid.";
        };
      };

      config = {
        assertions = map (user: {
          assertion = uidOf user != null;
          message = "nixlab.mullvadExitNode.tunnelOnlyUsers: ${user} needs a static users.users.${user}.uid. The firewall rule matches the numeric uid, because the ruleset is checked in a build sandbox that has no users.";
        }) cfg.tunnelOnlyUsers;

        services.tailscale.useRoutingFeatures = "client";

        networking.nftables.enable = true;

        # A tunnel-only user that has no route into the tunnel, or whose exit
        # node is gone, gets a rejection and not a leak over the LAN.
        #
        # The second rule catches what the first cannot. A packet with no owning
        # socket, such as one from a connection in TIME_WAIT, has no uid. It
        # still has the tunnel address as its source, and over any interface
        # but tailscale0 that address is a leak. Tailscale's own traffic and
        # Jellyfin on the LAN use the LAN address there, so the rule does not
        # touch them.
        networking.nftables.tables.nixlab-tunnel-only = lib.mkIf (cfg.tunnelOnlyUsers != [ ]) {
          family = "inet";
          content = ''
            chain output {
              type filter hook output priority filter; policy accept;
              meta skuid { ${
                lib.concatMapStringsSep ", " (u: toString (uidOf u)) cfg.tunnelOnlyUsers
              } } oifname != { "lo", "tailscale0" } counter reject
              ip saddr 100.64.0.0/10 oifname != { "lo", "tailscale0" } counter reject
              ip6 saddr fd7a:115c:a1e0::/48 oifname != { "lo", "tailscale0" } counter reject
            }
          '';
        };

        systemd.services.mullvad-exit-node = {
          description = "Pick a Mullvad exit node on Tailscale";
          after = [ "tailscaled.service" ];
          path = [ config.services.tailscale.package ];
          # A failed run must not fail a deploy, and a changed script must not
          # run on activation. The timer runs it.
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe select} ${lib.escapeShellArgs cfg.countries}";
          };
        };

        systemd.timers.mullvad-exit-node = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "1min";
            OnUnitActiveSec = "5min";
          };
        };
      };
    };
}
