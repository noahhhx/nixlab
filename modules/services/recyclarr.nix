{
  flake.modules.nixos.recyclarr =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      keys = "/run/recyclarr-keys";

      # Sonarr and Radarr make their own API keys and keep them in config.xml.
      # Reading them there keeps them out of the repo, and a migrated or changed
      # key needs no second copy.
      readKeys = pkgs.writeShellApplication {
        name = "recyclarr-keys";
        runtimeInputs = [ pkgs.gnused ];
        text = ''
          umask 077
          read_key() {
            local key
            key=$(sed -n 's:.*<ApiKey>\([^<]*\)</ApiKey>.*:\1:p' "$2/config.xml")
            if [ -z "$key" ]; then
              echo "no API key in $2/config.xml" >&2
              exit 1
            fi
            printf '%s' "$key" >"${keys}/$1"
          }
          read_key sonarr "${config.services.sonarr.dataDir}"
          read_key radarr "${config.services.radarr.dataDir}"
        '';
      };

      # A profile from the TRaSH guides, by its trash_id. Recyclarr adds the
      # custom formats that the guide gives the profile by default.
      profile = trash_id: {
        inherit trash_id;
        reset_unmatched_scores.enabled = true;
      };

      instance = app: {
        base_url = "http://localhost:${toString config.services.${app}.settings.server.port}";
        api_key._secret = "${keys}/${app}";
      };
    in
    {
      services.recyclarr = {
        enable = true;
        # There is no quality_definition here. It sets size limits for every
        # profile, also the ones that Recyclarr does not own.
        configuration = {
          radarr.movies = instance "radarr" // {
            quality_profiles = [
              (profile "d1d67249d3890e49bc12e275d989a7e9") # HD Bluray + WEB
              (profile "64fb5f9858489bdac2af690e27c8f42f") # UHD Bluray + WEB
            ];
            custom_format_groups.add = [
              { trash_id = "f8bf8eab4617f12dfdbd16303d8da245"; } # Golden Rule HD
              { trash_id = "ff204bbcecdd487d1cefcefdbf0c278d"; } # Golden Rule UHD
              { trash_id = "a3ac6af01d78e4f21fcb75f601ac96df"; } # Unwanted Formats
            ];
          };
          sonarr.shows = instance "sonarr" // {
            quality_profiles = [
              (profile "72dae194fc92bf828f32cde7744e51a1") # WEB-1080p
            ];
            custom_format_groups.add = [
              { trash_id = "158188097a58d7687dee647e04af0da3"; } # Golden Rule HD
              { trash_id = "59c3af66780d08332fdc64e68297098f"; } # Unwanted Formats
            ];
          };
        };
      };

      systemd.services.recyclarr-keys = {
        description = "Read the Sonarr and Radarr API keys for Recyclarr";
        after = [
          "sonarr.service"
          "radarr.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RuntimeDirectory = "recyclarr-keys";
          RuntimeDirectoryMode = "0700";
          RuntimeDirectoryPreserve = true;
          ExecStart = lib.getExe readKeys;
        };
      };

      systemd.services.recyclarr = {
        requires = [ "recyclarr-keys.service" ];
        after = [ "recyclarr-keys.service" ];
        # The nixpkgs module writes the config, with the API keys in it, so that
        # every user can read it.
        serviceConfig = {
          StateDirectoryMode = "0700";
          UMask = "0077";
        };
      };
    };
}
