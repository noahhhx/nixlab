# The nas host

The `nas` host in `modules/hosts/nas.nix` is the media server. It runs Jellyfin, Sonarr, Radarr, Prowlarr, Seerr, FlareSolverr, and qBittorrent. It joins the tailnet, and torrent traffic leaves only through a Mullvad exit node. The [media-stack](../features/media-stack.md) and [mullvad-exit-node](../features/mullvad-exit-node.md) features hold the setup. This page covers what is specific to this machine: the disks, the install, the first run, moving state from the old containers, and the backups.

## Hardware

- Intel i3-12100 with a UHD 730 iGPU, which does Quick Sync.
- 16 GB DDR4 and a B760M-K D4 board with a Realtek 2.5 GbE port.
- One 250 GB SATA SSD for the system, and one 8 TB IronWolf hard drive for the data. Up to two more hard drives come later.

## Disks

Both disks are partitioned and formatted by disko at install time.

| Disk | Layout | Mount | Options |
|---|---|---|---|
| SSD | 1 GB EFI system partition | `/boot` | `umask=0077` |
| SSD | btrfs subvolume `rootfs` | `/` | `compress=zstd`, `noatime` |
| SSD | btrfs subvolume `nix` | `/nix` | the same |
| SSD | btrfs subvolume `var-lib` | `/var/lib` | the same. It is mounted before activation, because the user and group ids that activation records live there |
| SSD | btrfs subvolume `snapshots` | `/.snapshots` | the same. btrbk keeps its read-only snapshots here |
| HDD | btrfs subvolume `data` | `/data` | `noatime`, `nofail` |
| HDD | btrfs subvolume `backup` | `/backup` | the same |

- **`/data` is one subvolume.** A hardlink cannot cross a subvolume, and Sonarr and Radarr hardlink finished downloads into the library. Do not split `/data/downloads` from `/data/media`.
- **btrfs on the HDD** checksums every block. The drive can later get a second disk with `btrfs device add` and be converted to raid1 with `btrfs balance start -dconvert=raid1 -mconvert=raid1 /data`, or the drives can sit under mergerfs.
- **A missing HDD does not stop the boot.** The mount is `nofail`, which keeps the boot from waiting for it. It has no device timeout, so a drive that is slow to spin up is still mounted when it appears, and the apps then start. Every app that uses `/data` has `RequiresMountsFor=/data`, so it does not start until the mount is up. The directories on `/data` come from a one-shot that waits for the mount, so nothing is written to the SSD.
- **Scrubs, SMART, and backups.** `services.btrfs.autoScrub` scrubs `/` and `/data` monthly. `services.smartd` runs a short self-test every day at 02:00 and a long one on Sundays at 03:00. Read the results with `sudo smartctl -a /dev/disk/by-id/<hdd>` and `journalctl -u smartd`.

## Install

The generic steps are in [add-a-host.md](../add-a-host.md). This host differs in these ways.

1. **Put in the real disk IDs.** `ssdId` and `hddId` at the top of `modules/hosts/nas.nix` are `CHANGE-ME` names that cannot exist, so an install fails before it erases anything. Boot the installer ISO, run `ls -l /dev/disk/by-id`, and use the `ata-...` names of the two drives, not the `-part1` entries. Tell them apart by size.
2. **Install with nixos-anywhere**, as in step 4 of add-a-host.md, with `--flake .#nas` and `modules/hosts/_facts/nas.nix`. The facts file brings the firmware that the Realtek port and the iGPU need, so keep what `nixos-generate-config` writes.
3. **Join the tailnet** as in step 6 of add-a-host.md, and disable key expiry.
4. **Grant the Mullvad exit nodes.** In the Tailscale admin console, add the Mullvad add-on and grant this device. Without it, `systemctl start mullvad-exit-node` fails and says so.
5. **Deploy**, `deploy .#nas`.

## First run

1. **Check the exit node.** The timer runs one minute after boot and every 5 minutes. To run it now, run `sudo systemctl start mullvad-exit-node`. Then run `tailscale status`. A Mullvad peer must show `exit node`.
2. **Check the exit address as the qBittorrent user.** The user has no shell, so use `sudo -u`:

   ```sh
   sudo -u qbittorrent curl -s https://am.i.mullvad.net/json
   ```

   The answer must say `"mullvad_exit_ip": true`. Run the same as your own user to see that the address differs.
3. **Set the qBittorrent password**, as the next section says.
4. **Set up the apps** over the tailnet: Prowlarr on port 9696, Sonarr on 8989, Radarr on 7878, Seerr on 5055, and Jellyfin on 8096. In Sonarr and Radarr, add qBittorrent as the download client with host `localhost`, port 8080, and the WebUI user and password. Set the root folders to `/data/media/shows` and `/data/media/movies`. In Prowlarr, add FlareSolverr at `http://localhost:8191`.
5. **Add the libraries in Jellyfin** at `/data/media/shows` and `/data/media/movies`. Under Playback, check that hardware acceleration shows Intel QuickSync, and play something that needs a transcode. The module's settings come back at every restart.

## Set the qBittorrent password

With no password in the config, qBittorrent makes a temporary one at each start, and logs it. Read it, log in at `http://nas:8080` as `admin`, and change the password under Tools, Options, WebUI:

```sh
journalctl -u qbittorrent | grep -i 'temporary password'
```

The unit saves the new hash and puts it back at every start, so it survives restarts and deploys. It is not in the repo.

## Move the state from the old containers

Do this before the first run, or stop the units first. The paths on `/data` are the same as in the old containers, so the apps' databases work unchanged.

1. **Stop the old containers**, and stop the new units: `sudo systemctl stop sonarr radarr prowlarr qbittorrent jellyfin seerr`.
2. **Copy `/data`** onto the HDD, keeping hardlinks and ownership details:

   ```sh
   rsync -aHAX --info=progress2 <old-host>:/data/ /data/
   ```

3. **Fix the group and the mode**, because the old files belong to the old containers' user:

   ```sh
   sudo chgrp -R media /data
   sudo chmod -R g+rwX /data
   sudo find /data -type d -exec chmod g+s {} +
   ```

4. **Copy each app's config directory** into its state directory, and give it to the user that owns it:

   | App | State directory | Owner |
   |---|---|---|
   | Sonarr | `/var/lib/sonarr/.config/NzbDrone` | `sonarr:media` |
   | Radarr | `/var/lib/radarr/.config/Radarr` | `radarr:media` |
   | Prowlarr | `/var/lib/private/prowlarr` | `root:root` (systemd hands it to its dynamic user at start) |
   | Seerr | `/var/lib/private/seerr` | `root:root`, as Prowlarr |
   | Jellyfin | `/var/lib/jellyfin` | `jellyfin:jellyfin` |
   | qBittorrent | `/var/lib/qBittorrent/qBittorrent` with `config/qBittorrent.conf` and `data/BT_backup` | `qbittorrent:media` |

   Copy the files that the old app keeps in its `/config`: the databases and the config files. Skip the logs and caches. Run `chown -R` with the owner above.
5. **Start the units.** The unit applies the module's settings over the old `qBittorrent.conf` and keeps its user name and password hash. The WebUI password of the old container still works. qBittorrent resumes the torrents in `BT_backup`. The save paths already match.

An app's own settings, such as its download client's host, may name the old container. Change them in the app.

## Backups

btrbk makes a read-only snapshot of `/var/lib` every night at 03:15 in `/.snapshots`, and sends it incrementally to `/backup` on the HDD. A btrfs snapshot is atomic, so the SQLite databases are as consistent as after a power cut, and no app stops. The SSD keeps snapshots for 2 days. The HDD keeps 7 days of all, then 14 daily, 8 weekly, and 6 monthly ones.

- To back up now, run `sudo systemctl start btrbk-nas`, and read `journalctl -u btrbk-nas`.
- To list the backups, run `sudo btrbk -c /etc/btrbk/nas.conf list backups`.
- To restore an app, stop it, copy the files from `/backup/var-lib.<timestamp>/<path>` back to `/var/lib/<path>`, and start it. To restore all of `/var/lib`, boot the installer, mount both filesystems, copy a backup back with `btrfs send` and `btrfs receive`, and make a writable subvolume from it with `btrfs subvolume snapshot`.

The backup is on the same machine, in the same case. It protects against a bad change and a failed SSD, not against a fire or a theft. It also holds no media. Copy `/backup` off the host too.

## Limits

- **No incoming peers.** Mullvad has no port forwarding, so the host cannot take incoming connections for torrents. Do not open a torrent port.
- **A failed `/data` mount needs a reset.** When the drive is missing, the mount fails, and the apps that use `/data` do not start. After you fix it, run `sudo systemctl reset-failed`, because the failed attempts used up the mount's start limit, and then `sudo systemctl start data.mount` and the apps.
- **The exit node can be wrong for up to 5 minutes.** If the exit node is set by hand to a node that is not Mullvad, the traffic of the kill switch's users leaves there until the next timer run.
- **Not tested in the VM.** The iGPU, transcoding, torrents, the tailnet, and a real Mullvad node. `vm-test-nas` checks the rest.

## The VM test

`vm-test-nas` in `modules/checks/vm-test-nas.nix` uses disko's own install test on the real host. It partitions two virtual disks with the host's layout, installs the host onto them, boots it, and then checks:

- The mounts are btrfs, from the declared subvolumes, with the SSD's and the HDD's mounts on separate devices.
- Every app unit is active and answers on its port, and from a LAN-side network namespace only Jellyfin's port is open.
- A file that qBittorrent writes, with the unit's own user, group, and umask, can be hardlinked into `/data/media/shows` by Sonarr, and Jellyfin can read it.
- A process running as `qbittorrent` cannot reach a peer over an ordinary interface, and another user can. The test removes the kill-switch table to show that the table is what blocks it, and it puts the table back to show that the block returns. Loopback works, and so does an interface named `tailscale0`.
- The exit node script, with a fake `tailscale` and a local TLS stand-in for am.i.mullvad.net, does nothing before login, fails and never sets the VPS when there is no Mullvad node, moves from the VPS to Mullvad, leaves a healthy node alone, rotates away from a dead, offline, or out-of-country node, and honours the order of the countries and the priority.
- qBittorrent's declared settings are applied, a password set in the WebUI survives restarts, and a setting changed in the WebUI is reset.
- btrbk makes a snapshot of `/var/lib` and sends the first copy whole and the second one incrementally.
- A failing `/data` mount stops the apps from starting, and nothing is written into `/data` on the SSD.
- Jellyfin's `encoding.xml` has `qsv`.

The VM has no iGPU, no internet, and no tailnet, so none of those is tested. disko's test VM has 1 GB of memory, so the test turns on zram swap. Run it with `./scripts/verify.sh vm`. It needs KVM.

