# Proves that a reinstall of the nas host keeps the HDD. It runs the three
# scripts that nixos-anywhere runs, built from the real host's disk layout, on
# two virtual disks: the default mode, `--disko-mode format`, and
# `--disko-mode mount`. See docs/hosts/nas.md.
{
  config,
  inputs,
  lib,
  ...
}:
let
  # The host's own layout. The two by-id names, which cannot exist, are
  # replaced by the VM's disks: vdb is the SSD and vdc is the HDD.
  layout = lib.filterAttrsRecursive (
    n: _: !lib.hasPrefix "_" n
  ) config.flake.nixosConfigurations.nas.config.disko.devices;
  onDevice =
    device: disk:
    disk
    // {
      inherit device;
      content = disk.content // {
        inherit device;
      };
    };
  devices = layout // {
    disk = layout.disk // {
      ssd = onDevice "/dev/vdb" layout.disk.ssd;
      hdd = onDevice "/dev/vdc" layout.disk.hdd;
    };
  };
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.vm-test-nas-reinstall = pkgs.testers.runNixOSTest {
        name = "nas-reinstall";

        nodes.machine =
          { pkgs, ... }:
          {
            imports = [ inputs.disko.nixosModules.disko ];
            disko.enableConfig = false;
            disko.devices = devices;
            boot.supportedFilesystems = [ "btrfs" ];
            environment.systemPackages = [ pkgs.btrfs-progs ];
            virtualisation.emptyDiskImages = [
              4096
              4096
            ];
            system.stateVersion = "26.05";
          };

        testScript =
          { nodes, ... }:
          let
            inherit (nodes.machine.system.build) diskoScript formatScript mountScript;
          in
          ''
            import os
            import re

            machine.start()
            machine.wait_for_unit("multi-user.target")

            ssd_root = "/dev/disk/by-partlabel/disk-ssd-root"
            hdd_data = "/dev/disk/by-partlabel/disk-hdd-data"


            def uuid(device):
                return machine.succeed(f"blkid -s UUID -o value {device}").strip()


            def mounted(mountpoint):
                """The device, filesystem type, and subvolume of what is mounted at /mnt<mountpoint>."""
                out = machine.succeed(f"findmnt -no SOURCE,FSTYPE,OPTIONS /mnt{mountpoint}").split()
                device = re.sub(r"\[.*\]", "", out[0])
                subvol = re.search(r"subvol=([^,]+)", out[2])
                return device, out[1], subvol.group(1) if subvol else None


            def check_mounts():
                """Every mount of the host's layout is there, from the right disk and subvolume."""
                expected = {
                    "": ("/dev/vdb2", "btrfs", "/rootfs"),
                    "/nix": ("/dev/vdb2", "btrfs", "/nix"),
                    "/var/lib": ("/dev/vdb2", "btrfs", "/var-lib"),
                    "/.snapshots": ("/dev/vdb2", "btrfs", "/snapshots"),
                    "/boot": ("/dev/vdb1", "vfat", None),
                    "/data": ("/dev/vdc1", "btrfs", "/data"),
                    "/backup": ("/dev/vdc1", "btrfs", "/backup"),
                }
                for mountpoint, want in expected.items():
                    assert mounted(mountpoint) == want, (mountpoint, mounted(mountpoint), want)


            # ---- the first install: the default mode, as on a new host

            machine.succeed("${diskoScript}")
            check_mounts()
            hdd_uuid = uuid(hdd_data)

            # Media and a backup on the HDD, and state on the SSD. The backup is a
            # snapshot as btrbk sends it: read-only, in the HDD's backup subvolume.
            machine.succeed("mkdir -p /mnt/data/media/movies && echo movie > /mnt/data/media/movies/film.mkv")
            machine.succeed("echo state > /mnt/var/lib/app-state")
            machine.succeed("btrfs subvolume snapshot -r /mnt/var/lib /mnt/.snapshots/var-lib.20260101T0000")
            machine.succeed("btrfs send -q /mnt/.snapshots/var-lib.20260101T0000 | btrfs receive /mnt/backup")
            machine.succeed("echo note > /mnt/backup/note")
            machine.succeed("test -f /mnt/backup/var-lib.20260101T0000/app-state")
            machine.succeed("sync && umount -R /mnt")

            # ---- the SSD fails and is replaced with a blank one. The machine is
            # switched off, and the SSD's image is deleted, so that the next start
            # creates a new empty one.

            machine.shutdown()
            os.remove(f"{machine.state_dir}/empty0.qcow2")
            machine.start()
            machine.wait_for_unit("multi-user.target")
            machine.fail("blkid /dev/vdb")
            assert uuid("/dev/vdc1") == hdd_uuid

            # ---- the reinstall. nixos-anywhere runs the format script with
            # --disko-mode format, and later the mount script with
            # --disko-mode mount. Between them, /var/lib comes back from the
            # backup, as docs/hosts/nas.md says.

            machine.succeed("${formatScript}")
            assert uuid(hdd_data) == hdd_uuid
            new_ssd_uuid = uuid(ssd_root)

            machine.succeed("mkdir -p /restore/ssd /restore/backup")
            machine.succeed(f"mount {ssd_root} /restore/ssd -o subvol=/")
            machine.succeed(f"mount {hdd_data} /restore/backup -o subvol=backup")
            newest = machine.succeed("ls -d /restore/backup/var-lib.* | sort | tail -n 1").strip().split("/")[-1]
            machine.succeed(f"btrfs send -q /restore/backup/{newest} | btrfs receive /restore/ssd")
            machine.succeed("btrfs subvolume delete /restore/ssd/var-lib")
            machine.succeed(f"btrfs subvolume snapshot /restore/ssd/{newest} /restore/ssd/var-lib")
            machine.succeed(f"btrfs subvolume delete /restore/ssd/{newest}")
            machine.succeed("umount /restore/ssd /restore/backup")

            machine.succeed("${mountScript}")
            check_mounts()

            # The media and the backups on the HDD survived, on the same filesystem.
            assert uuid(hdd_data) == hdd_uuid
            assert machine.succeed("cat /mnt/data/media/movies/film.mkv").strip() == "movie"
            assert machine.succeed("cat /mnt/backup/note").strip() == "note"
            machine.succeed("test -f /mnt/backup/var-lib.20260101T0000/app-state")
            # The SSD is the new one, and /var/lib on it is the restored state, in
            # the var-lib subvolume.
            assert uuid(ssd_root) == new_ssd_uuid
            assert machine.succeed("cat /mnt/var/lib/app-state").strip() == "state"
            assert mounted("/var/lib")[2] == "/var-lib"
            machine.succeed("touch /mnt/var/lib/writable")
            machine.succeed("sync && umount -R /mnt")

            # ---- the default mode, which nixos-anywhere runs when it gets no
            # --disko-mode, erases both disks. This is the difference that the
            # sequence above avoids.

            machine.succeed("${diskoScript}")
            check_mounts()
            assert uuid(hdd_data) != hdd_uuid
            machine.fail("test -e /mnt/data/media/movies/film.mkv")
            machine.fail("test -e /mnt/backup/note")
            machine.succeed("test -z \"$(ls -A /mnt/data)\"")
            machine.succeed("test -z \"$(ls -A /mnt/backup)\"")
            machine.succeed("umount -R /mnt")
          '';
      };
    };
}
