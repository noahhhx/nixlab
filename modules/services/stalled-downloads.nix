{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.stalled-downloads =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # A run is one strike when the torrent made no real progress. Twelve
      # strikes at a run every 30 minutes are 6 hours without progress.
      strikes = 12;
      interval = "30min";

      # Static, because the kill switch matches the numeric uid. The media
      # stack's ids start at 1400.
      uid = 1401;

      # The two servers that the mullvad-exit-node feature also asks. This user
      # can reach them only through the tunnel, so an answer means that the
      # tunnel works.
      tunnelChecks = [
        "https://am.i.mullvad.net/json"
        "https://www.cloudflare.com/cdn-cgi/trace"
      ];

      keys = "/run/${config.systemd.services.arr-keys.serviceConfig.RuntimeDirectory}";

      script = pkgs.writers.writePython3Bin "stalled-downloads" {
        flakeIgnore = [ "E501" ];
      } (builtins.readFile ./stalled-downloads.py);

      app =
        name:
        "--app ${name} http://localhost:${
          toString config.services.${name}.settings.server.port
        } %d/${name}";
    in
    {
      imports = [
        nixos.arr-keys
        nixos.mullvad-exit-node
      ];

      users.users.stalled-downloads = {
        isSystemUser = true;
        group = "stalled-downloads";
        inherit uid;
      };
      users.groups.stalled-downloads = { };

      nixlab.mullvadExitNode.tunnelOnlyUsers = [ "stalled-downloads" ];

      systemd.services.stalled-downloads = {
        description = "Remove torrents that make no progress from Sonarr and Radarr";
        # Without the kill switch, a dead tunnel could look alive over the
        # home connection, and every torrent would be judged as stalled.
        requires = [
          "arr-keys.service"
          "nftables.service"
        ];
        after = [
          "arr-keys.service"
          "nftables.service"
          "radarr.service"
          "sonarr.service"
          "tailscaled.service"
        ];
        environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
        serviceConfig = {
          Type = "oneshot";
          User = "stalled-downloads";
          StateDirectory = "stalled-downloads";
          StateDirectoryMode = "0700";
          # systemd reads the key files as root, and only this user can read
          # the copies in %d. The keys are not in the command line.
          LoadCredential = [
            "sonarr:${keys}/sonarr"
            "radarr:${keys}/radarr"
          ];
          ExecStart = lib.concatStringsSep " " (
            [
              (lib.getExe script)
              "--state %S/stalled-downloads/state.json"
              "--strikes ${toString strikes}"
              (app "sonarr")
              (app "radarr")
            ]
            ++ map (url: "--tunnel-url ${url}") tunnelChecks
          );
        };
      };

      systemd.timers.stalled-downloads = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "10min";
          OnUnitActiveSec = interval;
        };
      };
    };
}
