{ config, ... }:
let
  inherit (config.flake.modules) nixos;

  # Static ids, so that file ownership on /data survives a reinstall.
  mediaId = 1400;

  # Services that read or write /data.
  dataApps = [
    "jellyfin"
    "qbittorrent"
    "radarr"
    "sonarr"
  ];
in
{
  flake.modules.nixos.media-stack =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      qbConfig = "${config.services.qbittorrent.profileDir}/qBittorrent/config";
      qbConf = "${qbConfig}/qBittorrent.conf";
      qbCarry = "${qbConfig}/webui-credentials";

      # The nixpkgs module copies serverConfig over qBittorrent.conf on every
      # start. These two steps carry the WebUI user name and password hash across
      # that copy, so that a password set in the WebUI, or one that came with a
      # migrated config, stays. The password is not in the repo.
      keepCredentials = pkgs.writeShellApplication {
        name = "qbittorrent-keep-credentials";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gawk
        ];
        text = ''
          umask 077
          [ -f "${qbConf}" ] || exit 0
          # qBittorrent 5 stores them in [WebUI]. A config from an older
          # version has them in [Preferences] as WebUI\Username.
          found=$(awk '
            /^\[/ { section = $0; next }
            section == "[WebUI]" && /^(Username|Password_PBKDF2)=/ { print }
            section == "[Preferences]" && /^WebUI\\(Username|Password_PBKDF2)=/ { sub(/^WebUI\\/, ""); print }
          ' "${qbConf}")
          case $found in
            *Password_PBKDF2=*)
              printf '%s\n' "$found" >"${qbCarry}.new"
              mv "${qbCarry}.new" "${qbCarry}"
              ;;
          esac
        '';
      };

      restoreCredentials = pkgs.writeShellApplication {
        name = "qbittorrent-restore-credentials";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnused
        ];
        text = ''
          [ -f "${qbCarry}" ] || exit 0
          sed -i '/^\[WebUI\]$/r ${qbCarry}' "${qbConf}"
        '';
      };

      # /data is a nofail mount. With tmpfiles, a missing drive would get these
      # directories on the SSD, and the apps would fill it.
      mediaDirs = pkgs.writeShellApplication {
        name = "media-dirs";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          install -d -m 2775 -o root -g media \
            /data/media /data/media/movies /data/media/shows \
            /data/downloads /data/downloads/incomplete
        '';
      };
    in
    {
      imports = [ nixos.mullvad-exit-node ];

      users.groups.media.gid = mediaId;
      users.users.qbittorrent.uid = mediaId;
      users.users.jellyfin.extraGroups = [
        "media"
        "render"
      ];

      nixlab.mullvadExitNode.tunnelOnlyUsers = [ "qbittorrent" ];

      services.sonarr = {
        enable = true;
        group = "media";
      };
      services.radarr = {
        enable = true;
        group = "media";
      };
      services.prowlarr.enable = true;
      services.seerr.enable = true;
      services.flaresolverr.enable = true;

      services.qbittorrent = {
        enable = true;
        group = "media";
        serverConfig = {
          LegalNotice.Accepted = true;
          Network.PortForwardingEnabled = false;
          BitTorrent = {
            ExcludedFileNamesEnabled = true;
            Session = {
              Interface = "tailscale0";
              InterfaceName = "tailscale0";
              Port = 6881;
              LSDEnabled = false;
              DefaultSavePath = "/data/downloads";
              TempPathEnabled = true;
              TempPath = "/data/downloads/incomplete";
              DisableAutoTMMByDefault = false;
              # A torrent that is written sparsely fragments on a btrfs hard
              # drive. Preallocation reserves the whole file first.
              Preallocation = true;
              QueueingSystemEnabled = true;
              MaxActiveDownloads = 8;
              MaxActiveUploads = 8;
              MaxActiveTorrents = 15;
              IgnoreSlowTorrentsForQueueing = true;
              GlobalMaxRatio = 2;
              GlobalMaxSeedingMinutes = 240;
              ShareLimitAction = "Stop";
              ExcludedFileNames = "*.exe, *.scr, *.bat, *.cmd, *.lnk, *.zipx, *.msi, *.vbs, *.js";
            };
          };
          WebUI = {
            # Quoted, because an unquoted semicolon starts a comment in this
            # file, and everything after it is lost.
            ServerDomains = ''"${config.networking.hostName};localhost"'';
            LocalHostAuth = true;
          };
        };
      };

      services.jellyfin = {
        enable = true;
        forceEncodingConfig = true;
        hardwareAcceleration = {
          enable = true;
          type = "qsv";
          device = "/dev/dri/renderD128";
        };
        transcoding = {
          enableHardwareEncoding = true;
          enableToneMapping = true;
          throttleTranscoding = true;
          hardwareDecodingCodecs = {
            h264 = true;
            hevc = true;
            hevc10bit = true;
            vp9 = true;
            av1 = true;
            mpeg2 = true;
            vc1 = true;
          };
          hardwareEncodingCodecs = {
            hevc = true;
            av1 = false;
          };
        };
      };

      hardware.graphics = {
        enable = true;
        extraPackages = with pkgs; [
          intel-media-driver
          vpl-gpu-rt
          intel-compute-runtime
        ];
      };

      # Only Jellyfin and Seerr are open to the LAN. Seerr is for the TV, where
      # Wholphin sends its requests. The rest is reachable over tailscale0, which
      # the tailscale feature trusts.
      networking.firewall.allowedTCPPorts = [
        5055
        8096
      ];
      networking.firewall.allowedUDPPorts = [ 7359 ];

      systemd.services = lib.mkMerge [
        (lib.genAttrs dataApps (_: {
          requires = [ "media-dirs.service" ];
          after = [ "media-dirs.service" ];
          unitConfig.RequiresMountsFor = [ "/data" ];
        }))
        {
          media-dirs = {
            description = "Create the media and download directories on /data";
            wantedBy = [ "multi-user.target" ];
            unitConfig.RequiresMountsFor = [ "/data" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = lib.getExe mediaDirs;
            };
          };

          # The nixpkgs modules set 0022 without mkDefault. The group must be
          # able to write, so that Sonarr and Radarr can hardlink and move
          # what qBittorrent wrote.
          sonarr.serviceConfig.UMask = lib.mkForce "0002";
          radarr.serviceConfig.UMask = lib.mkForce "0002";

          # Without the kill switch, a torrent could leave over the LAN. Requires
          # keeps the unit from starting when nftables.service fails, and stops
          # it when the rules are taken away.
          qbittorrent = {
            requires = [ "nftables.service" ];
            after = [
              "tailscaled.service"
              "nftables.service"
            ];
            serviceConfig = {
              UMask = "0002";
              ExecStartPre = lib.mkMerge [
                (lib.mkBefore [ (lib.getExe keepCredentials) ])
                (lib.mkAfter [ (lib.getExe restoreCredentials) ])
              ];
            };
          };

          jellyfin.environment.LIBVA_DRIVER_NAME = "iHD";

          # Its Chromium leaks memory, and an unbounded container once hung the
          # old host.
          flaresolverr.serviceConfig.MemoryMax = "1G";
        }
      ];
    };
}
