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

      # Tailscale's own "auto:any" is no use here. It prefers a node that has a
      # DERP home over every Mullvad node, which has none, so it picks the
      # VPS. This script picks a Mullvad node by itself and checks the choice.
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

          # The current node is healthy when it is a Mullvad node that is online
          # and in an allowed country, and Mullvad itself says that the traffic
          # leaves through a Mullvad server.
          if [ -n "$current" ] \
            && jq -e --arg ip "$current" --argjson countries "$countries_json" \
              'any(.[]; .ip == $ip and .online and (.country | IN($countries[])))' <<<"$nodes" >/dev/null \
            && curl -fsS --max-time 20 --retry 2 https://am.i.mullvad.net/json | jq -e '.mullvad_exit_ip == true' >/dev/null; then
            echo "exit node $current is a healthy Mullvad node. Nothing to change."
            exit 0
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
        networking.nftables.tables.nixlab-tunnel-only = lib.mkIf (cfg.tunnelOnlyUsers != [ ]) {
          family = "inet";
          content = ''
            chain output {
              type filter hook output priority filter; policy accept;
              meta skuid { ${
                lib.concatMapStringsSep ", " (u: toString (uidOf u)) cfg.tunnelOnlyUsers
              } } oifname != { "lo", "tailscale0" } counter reject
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
