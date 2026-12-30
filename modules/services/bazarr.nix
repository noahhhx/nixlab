{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.bazarr =
    { config, lib, ... }:
    let
      keys = "/run/${config.systemd.services.arr-keys.serviceConfig.RuntimeDirectory}";

      instance = app: {
        ip = "127.0.0.1";
        port = config.services.${app}.settings.server.port;
        apikey._secret = "${keys}/${app}";
      };
    in
    {
      imports = [ nixos.arr-keys ];

      # The media-stack feature makes the media group and media-dirs.service.
      # The language profile, the providers and the login are not here. They
      # live in Bazarr's database and web UI.
      services.bazarr = {
        enable = true;
        group = "media";
        settings = {
          general = {
            use_sonarr = true;
            use_radarr = true;
            use_embedded_subs = true;
          };
          sonarr = instance "sonarr";
          radarr = instance "radarr";
        };
      };

      systemd.services.bazarr = {
        requires = [
          "arr-keys.service"
          "media-dirs.service"
        ];
        after = [
          "arr-keys.service"
          "media-dirs.service"
        ];
        # /data is a nofail mount. Without it, Bazarr would write subtitles
        # to the SSD.
        unitConfig.RequiresMountsFor = [ "/data" ];
        # The nixpkgs module sets no UMask. The group must be able to write,
        # as it must for Sonarr and Radarr.
        serviceConfig.UMask = "0002";
      };
    };
}
