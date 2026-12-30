{
  flake.modules.nixos.arr-keys =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # Sonarr and Radarr make their own API keys and keep them in config.xml.
      # Reading them there keeps them out of the repo, and a migrated or changed
      # key needs no second copy.
      readKeys = pkgs.writeShellApplication {
        name = "arr-keys";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnused
        ];
        text = ''
          umask 077
          read_key() {
            local key tries=0
            # On the first start, the app has not written its config yet.
            # Bazarr requires this unit and does not start again by itself.
            while :; do
              key=$(sed -n 's:.*<ApiKey>\([^<]*\)</ApiKey>.*:\1:p' "$2/config.xml" 2>/dev/null || true)
              if [ -n "$key" ] || [ "$tries" -ge 120 ]; then
                break
              fi
              tries=$((tries + 1))
              sleep 1
            done
            if [ -z "$key" ]; then
              echo "no API key in $2/config.xml" >&2
              exit 1
            fi
            printf '%s' "$key" >"/run/arr-keys/$1"
          }
          read_key sonarr "${config.services.sonarr.dataDir}"
          read_key radarr "${config.services.radarr.dataDir}"
        '';
      };
    in
    {
      # Recyclarr and stalled-downloads both import this module. The key lets
      # the module system load it once.
      key = "nixlab-arr-keys";

      systemd.services.arr-keys = {
        description = "Read the Sonarr and Radarr API keys";
        after = [
          "sonarr.service"
          "radarr.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RuntimeDirectory = "arr-keys";
          RuntimeDirectoryMode = "0700";
          RuntimeDirectoryPreserve = true;
          ExecStart = lib.getExe readKeys;
        };
      };
    };
}
