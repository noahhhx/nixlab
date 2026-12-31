{ ... }:
{
  flake.modules.nixos.samba =
    { lib, pkgs, ... }:
    let
      # /data/files is its own subvolume, so that a snapshot of it holds no
      # media or downloads. disko makes subvolumes only at install, so this
      # makes it on a host that is already installed. It never touches what is
      # inside.
      filesDir = pkgs.writeShellApplication {
        name = "samba-files-dir";
        runtimeInputs = [
          pkgs.btrfs-progs
          pkgs.coreutils
        ];
        text = ''
          if [ -e /data/files ]; then
            if ! btrfs subvolume show /data/files >/dev/null 2>&1; then
              echo "/data/files exists but is not a btrfs subvolume. Move it aside and run this again." >&2
              exit 1
            fi
          else
            btrfs subvolume create /data/files
          fi
          chown noah:users /data/files
          chmod 0700 /data/files
        '';
      };
    in
    {
      # The firewall trusts tailscale0, so SMB is reachable on the tailnet and
      # stays closed to the LAN. The password is not in the repo: set it once
      # with `sudo smbpasswd -a noah`.
      services.samba = {
        enable = true;
        openFirewall = false;
        nmbd.enable = false;
        winbindd.enable = false;
        settings = {
          global = {
            "server min protocol" = "SMB3";
            "map to guest" = "never";
            "load printers" = "no";
            "printcap name" = "/dev/null";
            "disable spoolss" = "yes";
          };
          files = {
            path = "/data/files";
            "read only" = "no";
            "valid users" = "noah";
          };
          media = {
            path = "/data/media";
            "read only" = "yes";
            "valid users" = "noah";
          };
        };
      };

      # Without the drive, smbd stays down instead of writing to the SSD.
      systemd.services = {
        samba-files-dir = {
          description = "Create the files subvolume on /data";
          wantedBy = [ "multi-user.target" ];
          unitConfig.RequiresMountsFor = [ "/data" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe filesDir;
          };
        };
        samba-smbd = {
          requires = [ "samba-files-dir.service" ];
          after = [ "samba-files-dir.service" ];
          unitConfig.RequiresMountsFor = [ "/data" ];
        };
      };
    };
}
