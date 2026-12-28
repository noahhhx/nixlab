{ config, ... }:
let
  inherit (config.flake.modules) nixos;

  # The disks have fixed names, so that a changed /dev/sdX order cannot make the
  # installer erase the wrong one. The SSD has no wwn- name, and its ata- name
  # carries the serial number, so it is named by its SATA port. Check the port
  # before a reinstall if you moved a cable.
  ssdId = "/dev/disk/by-path/pci-0000:00:17.0-ata-5";
  # The HDD is not fitted yet, and this name cannot exist. It does not protect
  # the SSD: the default install erases the SSD, and then fails on this name.
  # When the drive is in, take its wwn- name from: ls -l /dev/disk/by-id
  hddId = "/dev/disk/by-id/CHANGE-ME-hdd-8TB";

  # One subvolume per mount, so that a snapshot of /var/lib holds no media.
  ssdMount = [
    "compress=zstd"
    "noatime"
  ];

  # The drive may be missing. The host must still boot, and the apps that need
  # /data wait for the mount instead of writing to the SSD. systemd's default
  # device timeout applies, so that a slow spin-up does not leave the apps
  # down. nofail already keeps the boot from waiting.
  hddMount = [
    "noatime"
    "nofail"
  ];
in
{
  hosts.nas.module = {
    imports = [
      ./_facts/nas.nix
      nixos.media-stack
      nixos.mullvad-exit-node
      nixos.recyclarr
      nixos.stalled-downloads
    ];

    disko.devices.disk = {
      ssd = {
        type = "disk";
        device = ssdId;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "1G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                subvolumes = {
                  "/rootfs" = {
                    mountpoint = "/";
                    mountOptions = ssdMount;
                  };
                  "/nix" = {
                    mountpoint = "/nix";
                    mountOptions = ssdMount;
                  };
                  "/var-lib" = {
                    mountpoint = "/var/lib";
                    mountOptions = ssdMount;
                  };
                  # Where btrbk puts its read-only snapshots, on the same
                  # filesystem as the subvolume that they copy.
                  "/snapshots" = {
                    mountpoint = "/.snapshots";
                    mountOptions = ssdMount;
                  };
                };
              };
            };
          };
        };
      };

      hdd = {
        type = "disk";
        device = hddId;
        content = {
          type = "gpt";
          partitions.data = {
            size = "100%";
            content = {
              type = "btrfs";
              # Later: btrfs device add, then convert to raid1, or put several
              # drives under mergerfs.
              subvolumes = {
                # One subvolume for downloads and media, because a hardlink
                # cannot cross a subvolume boundary.
                "/data" = {
                  mountpoint = "/data";
                  mountOptions = hddMount;
                };
                "/backup" = {
                  mountpoint = "/backup";
                  mountOptions = hddMount;
                };
              };
            };
          };
        };
      };
    };

    # The state must be mounted before the system activates, or the user and
    # group ids that activation records in /var/lib/nixos would be hidden
    # by the mount.
    fileSystems."/var/lib".neededForBoot = true;

    # Checksummed filesystems need a scrub to find a bad block while a good
    # copy still exists. A scrub reads every block, so run it monthly.
    services.btrfs.autoScrub = {
      enable = true;
      interval = "monthly";
      fileSystems = [
        "/"
        "/data"
      ];
    };

    # A short self-test every day at 02:00, and a long one on Sunday at 03:00.
    services.smartd = {
      enable = true;
      defaults.monitored = "-a -o on -S on -s (S/../.././02|L/../../7/03)";
    };

    # A btrfs snapshot is atomic, so the SQLite databases in /var/lib are as
    # consistent as after a power cut, and no app has to stop. Each night the
    # snapshot goes to the HDD, and only what changed is sent.
    services.btrbk.instances.nas = {
      onCalendar = "*-*-* 03:15:00";
      settings = {
        timestamp_format = "long";
        snapshot_dir = "/.snapshots";
        snapshot_preserve_min = "2d";
        target_preserve_min = "7d";
        target_preserve = "14d 8w 6m";
        subvolume."/var/lib" = {
          snapshot_name = "var-lib";
          target."/backup" = { };
        };
      };
    };
    # Without the HDD, /backup is a bare directory on the SSD.
    systemd.services.btrbk-nas.unitConfig.RequiresMountsFor = [ "/backup" ];

    networking.hostName = "nas";
    nixpkgs.hostPlatform = "x86_64-linux";
    system.stateVersion = "26.11";
  };
}
