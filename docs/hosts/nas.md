# The nas host

The `nas` host in `modules/hosts/nas.nix` is the media server. It runs Jellyfin, Sonarr, Radarr, Bazarr, Prowlarr, Seerr, FlareSolverr, and qBittorrent. It joins the tailnet, and the whole host's internet traffic leaves through a Mullvad exit node. A kill switch covers only qBittorrent: if the exit node is gone, the other apps fall back to the home address, and qBittorrent gets errors and sends nothing. The [media-stack](../features/media-stack.md) and [mullvad-exit-node](../features/mullvad-exit-node.md) features hold the setup. This page covers what is specific to this machine: the disks, the install, the reinstall, the first run, moving state from the old containers, and the backups.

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
- **A missing HDD does not stop the boot.** The mount is `nofail`, which keeps the boot from waiting for it. A drive that is slow to spin up has systemd's default time limit, 90 seconds, to appear. After that the mount fails, and it needs the reset under [Limits](#limits). Every app that uses `/data` has `RequiresMountsFor=/data`, so it does not start until the mount is up. The directories on `/data` come from a one-shot that waits for the mount, so nothing is written to the SSD.
- **Scrubs, SMART, and backups.** `services.btrfs.autoScrub` scrubs `/` and `/data` monthly. `services.smartd` runs a short self-test every day at 02:00 and a long one on Sundays at 03:00. Read the results with `sudo smartctl -a /dev/disk/by-id/<hdd>` and `journalctl -u smartd`.

## Install

> [!WARNING]
> The default `nixos-anywhere` command erases **every disk of this host**: the SSD and the HDD, with all the media and backups on it. Use it only on a new machine, or when you mean to lose everything. To reinstall and keep the HDD, follow [Reinstall](#reinstall-and-keep-the-hdd) instead.

The generic steps are in [add-a-host.md](../add-a-host.md). This host differs in these ways.

1. **Put in the real disk names.** They are `ssdId` and `hddId` at the top of `modules/hosts/nas.nix`. Boot the installer ISO, run `ls -l /dev/disk/by-id`, and use the `wwn-...` name, not the `-part1` entries. Do not use the `ata-...` name. It carries the drive's serial number, and this repo is public. The current SSD has no `wwn-...` name, so `ssdId` names its SATA port instead, from `/dev/disk/by-path`. Before a reinstall, check that the SSD is still on that port. Do not use `/dev/sda` or `/dev/sdb`. The two disks swapped those names on a reboot.
2. **Install with nixos-anywhere**, as in step 4 of add-a-host.md, with `--flake .#nas` and `modules/hosts/_facts/nas.nix`. The facts file brings the firmware that the Realtek port and the iGPU need, so keep what `nixos-generate-config` writes.
3. **Join the tailnet** as in step 6 of add-a-host.md, and disable key expiry.
4. **Grant the Mullvad exit nodes.** In the Tailscale admin console, add the Mullvad add-on and grant this device. Without it, `systemctl start mullvad-exit-node` fails and says so.
5. **Deploy**, `deploy .#nas`.

### Add the HDD to a running host

The host was installed on 2026-12-28 without the HDD, with a disko script that covered only the SSD. The HDD was added on 2026-12-30 with the commands below. Use them again for a replacement drive. The installed system already mounts `/data` and `/backup` by partition label, and waits for them. So do not run nixos-anywhere to add the drive, because that erases the SSD. Give the drive the layout that disko would have made:

> [!WARNING]
> This erases the drive in `HDD`. Check its size with `lsblk` first.

```sh
HDD=/dev/disk/by-id/wwn-XXXX
sudo nix shell nixpkgs#gptfdisk -c sgdisk --clear --new=1:0:0 \
	--change-name=1:disk-hdd-data --typecode=1:8300 "$HDD"
sudo udevadm settle
sudo mkfs.btrfs /dev/disk/by-partlabel/disk-hdd-data
sudo mkdir -p /tmp/hdd
sudo mount -t btrfs /dev/disk/by-partlabel/disk-hdd-data /tmp/hdd
sudo btrfs subvolume create /tmp/hdd/data
sudo btrfs subvolume create /tmp/hdd/backup
sudo umount /tmp/hdd
sudo reboot
```

Then put the drive's `wwn-...` name in `hddId`, and commit it.

On a first start, `arr-keys` waits up to two minutes for Sonarr and Radarr to make their API keys. If the wait runs out, `recyclarr` and `bazarr` do not start. When both apps run, run `sudo systemctl start recyclarr bazarr`.

A reboot stops a long SMART test, so start one only after the last reboot.

### If disko fails with "NTFS signature is missing"

On the graphical 26.05 installer ISO, the default disko script failed twice right after `mkfs.btrfs`: `mount` tried NTFS on the new partition. The same `mount` worked a few seconds later, so it looks like a race. The filesystem is good. On a new install, continue with the two runs in [Reinstall](#reinstall-and-keep-the-hdd), the `format` mode and then the `mount` mode. They keep what exists.

## Reinstall and keep the HDD

> [!WARNING]
> The default command, with no `--disko-mode`, **erases every disk of this host**, media and backups included. The sequence below is the only one on this page that keeps the HDD. Read all of it before you start.

Use this when the SSD fails or you want a clean system, and `/data` and `/backup` must stay. It takes two `nixos-anywhere` runs, because disko's `format` mode creates only what is missing and mounts nothing, and its `mount` mode only mounts. The default mode destroys, formats, and mounts.

1. **Fit the new SSD** and leave the HDD in. Boot the installer ISO, run `ls -l /dev/disk/by-id`, and put the new SSD's `wwn-...` name in `ssdId`. Keep the HDD's name in `hddId`.
2. **Format what is missing.** This kexecs into the installer, and formats the blank SSD. It leaves the HDD, which already has a partition table and filesystems:

   ```sh
   nixos-anywhere \
   	--flake .#nas \
   	--generate-hardware-config nixos-generate-config modules/hosts/_facts/nas.nix \
   	--disko-mode format --phases kexec,disko \
   	--target-host root@<ip>
   ```

3. **Restore `/var/lib`, if you have a backup.** Skip this to start with empty app state. Log in to the installer with `ssh root@<ip>`. disko has made an empty `var-lib` subvolume on the new SSD, and the host mounts the subvolume with that name at `/var/lib`. The backup is a read-only subvolume `var-lib.<timestamp>` in the HDD's `backup` subvolume. Receive it, and make a writable copy under the name `var-lib`:

   ```sh
   mkdir -p /restore/ssd /restore/backup
   mount /dev/disk/by-partlabel/disk-ssd-root /restore/ssd -o subvol=/
   mount /dev/disk/by-partlabel/disk-hdd-data /restore/backup -o subvol=backup
   ls /restore/backup
   btrfs send /restore/backup/var-lib.<timestamp> | btrfs receive /restore/ssd
   btrfs subvolume delete /restore/ssd/var-lib
   btrfs subvolume snapshot /restore/ssd/var-lib.<timestamp> /restore/ssd/var-lib
   btrfs subvolume delete /restore/ssd/var-lib.<timestamp>
   umount /restore/ssd /restore/backup
   ```

   Pick the newest `<timestamp>` that `ls` shows. The new SSD has no common snapshot with the HDD, so the next btrbk run sends a full copy once.
4. **Mount, install, and reboot.** The first run left the machine in the installer, so this run skips `kexec`. It still generates the facts file:

   ```sh
   nixos-anywhere \
   	--flake .#nas \
   	--generate-hardware-config nixos-generate-config modules/hosts/_facts/nas.nix \
   	--disko-mode mount --phases disko,install,reboot \
   	--target-host root@<ip>
   ```

   Do not reboot between the two runs. The installer lives in RAM. If you did, run step 2 again. It changes nothing that exists.
5. **Commit the new `ssdId` and the facts file**, and run `deploy .#nas` as usual. The host keeps its Tailscale identity only if you restored `/var/lib`. Without it, join the tailnet again, as in the install steps, and remove the old node in the admin console.

What each claim rests on:

- **`format` leaves the HDD.** disko creates a partition table, a filesystem, or a subvolume only when the disk has none, and `vm-test-nas-reinstall` shows it. In a VM with the host's layout, it writes a file to `/data` and `/backup`, replaces the SSD with a blank one, runs the format script, restores `/var/lib` with the commands above, and runs the mount script. Both files survive, on the same filesystem, and every mount comes from the right disk and subvolume. It then runs the default mode, and both files are gone.
- **The second run works on an installer that is already running.** This is from the source of nixos-anywhere 1.14, not from a run. Without the `kexec` phase, it assumes that kexec has run and connects as `root`. It gathers the machine's facts and generates the hardware config whatever the phases are. The `disko` phase runs the script of the `--disko-mode` that you gave. The test does not run nixos-anywhere itself.

## First run

1. **Check the exit node.** The timer runs one minute after boot and every 5 minutes. To run it now, run `sudo systemctl start mullvad-exit-node`. Then run `tailscale status`. A Mullvad peer must show `exit node`.
2. **Check the exit address as the qBittorrent user.** The user has no shell, so use `sudo -u`:

   ```sh
   sudo -u qbittorrent curl -s https://am.i.mullvad.net/json
   ```

   The answer must say `"mullvad_exit_ip": true`. Your own user gets the same answer, because the whole host's traffic uses the exit node. The kill switch is what differs: if the exit node goes away, your own user falls back to the home address, and qBittorrent gets errors.
3. **Check the DNS.** Run `tailscale dns status`, and read all of it. It must not show a LAN resolver, such as the router's address, among the resolvers or in the system DNS configuration. If it does, tracker names can go to the router or the ISP, and not through the tunnel. Set the DNS servers in the Tailscale admin console, so that the host uses only resolvers that you chose, and that the tunnel reaches. With a Mullvad exit node and no global nameservers, Tailscale uses a resolver of the exit node. This is from Tailscale's documentation and issues, and nothing here tests it.
4. **Set the qBittorrent password**, as the next section says.
5. **Set up the apps** over the tailnet: Prowlarr on port 9696, Sonarr on 8989, Radarr on 7878, Seerr on 5055, and Jellyfin on 8096. In Sonarr and Radarr, add qBittorrent as the download client with host `localhost`, port 8080, and the WebUI user and password. Set the root folders to `/data/media/shows` and `/data/media/movies`. In Prowlarr, add FlareSolverr at `http://localhost:8191`. In Sonarr and Radarr, check that Settings, Download Clients, Failed Download Handling has **Redownload** on. It is on by default, and the [stalled-downloads feature](../features/stalled-downloads.md) needs it to search again after it removes a torrent. On every indexer in both apps, set **Fail Downloads** to Executables and Potentially Dangerous, and turn on **Reject Blocklisted Torrent Hashes While Grabbing**. In Prowlarr, turn on the same hash option under Settings, Apps, for both apps. qBittorrent already skips `.exe` files, and with these settings the app also blocklists the fake release and searches again. A Prowlarr sync keeps Fail Downloads, but a new indexer starts without it.
6. **Add the libraries in Jellyfin** at `/data/media/shows` and `/data/media/movies`. Under Playback, check that hardware acceleration shows Intel QuickSync, and play something that needs a transcode. The module's settings come back at every restart.
7. **Set up Bazarr** on port 6767, as [its page](../features/bazarr.md#common-tasks) says.
8. **Set the subtitles of each Jellyfin user**, under Playback and Subtitles. Set the subtitle mode to Smart, the subtitle and audio languages to English, and turn off **Play default audio track regardless of language** and **Set subtitle track based on previous item**. Smart shows forced subtitles on English audio and full subtitles on other audio. An audio track with no language counts as foreign, so tag it.

## Set the qBittorrent password

With no password in the config, qBittorrent makes a temporary one at each start, and logs it. Read it, log in at `http://nas:8080` as `admin`, and change the password under Tools, Options, WebUI:

```sh
journalctl -u qbittorrent | grep -i 'temporary password'
```

The unit saves the new hash and puts it back at every start, so it survives restarts and deploys. It is not in the repo.

## Move the state from the old containers

The old apps ran as containers, and their media sat on three separate drives. Here all of it merges into `/data/media/movies` and `/data/media/shows` on one drive. The paths of the downloads, `/data/downloads`, stay the same. Do this before the first run, or stop the units first. Keep the old host as it is until the end.

1. **Stop the old containers**, and stop the new units: `sudo systemctl stop sonarr radarr prowlarr qbittorrent jellyfin seerr`.
2. **Check for name clashes before you copy.** Two drives can hold a folder or file with the same name. Compare the names of the three sources, and settle each clash by hand, before anything lands in the same place:

   ```sh
   ls <drive-1>/movies <drive-2>/movies <drive-3>/movies | sort | uniq -d
   ls <drive-1>/shows <drive-2>/shows <drive-3>/shows | sort | uniq -d
   ```

   Nothing in the output means no clash at the top level. Folders with the same name can still hold files with the same name, so compare those too.
3. **Copy, and delete nothing at the source.** Repeat for each drive. Do not use `--delete` or `--remove-source-files`:

   ```sh
   rsync -aHAX --info=progress2 <old-host>:<drive>/movies/ /data/media/movies/
   rsync -aHAX --info=progress2 <old-host>:<drive>/shows/ /data/media/shows/
   ```

   Copy `/data/downloads` the same way, if a torrent is still seeding.
4. **Fix the group and the mode**, because the old files belong to the old containers' user:

   ```sh
   sudo chgrp -R media /data
   sudo chmod -R g+rwX /data
   sudo find /data -type d -exec chmod g+s {} +
   ```

5. **Copy each app's config directory** into its state directory, and give it to the user that owns it:

   | App | State directory | Owner |
   |---|---|---|
   | Sonarr | `/var/lib/sonarr/.config/NzbDrone` | `sonarr:media` |
   | Radarr | `/var/lib/radarr/.config/Radarr` | `radarr:media` |
   | Prowlarr | `/var/lib/private/prowlarr` | `root:root` (systemd hands it to its dynamic user at start) |
   | Seerr | `/var/lib/private/seerr` | `root:root`, as Prowlarr |
   | Jellyfin | `/var/lib/jellyfin` | `jellyfin:jellyfin` |
   | qBittorrent | `/var/lib/qBittorrent/qBittorrent` | `qbittorrent:media` |

   Copy the files that the old app keeps in its `/config`: the databases and the config files. Skip the logs and caches. Run `chown -R` with the owner above. Jellyfin and qBittorrent need more care, as the next sections say.
6. **Start the units**, and change the settings that name the old containers, as the sections below say.

### Radarr and Sonarr

- **Radarr's paths match as they are.** Its movies are in `/data/media/movies`, and nothing changes.
- **Sonarr has a second root folder, `/data/media2/shows`.** Its series moved to `/data/media/shows` with the merge. In Sonarr, add `/data/media/shows` as a root folder if it is not there. Open Series, then the mass editor, select the series whose path starts with `/data/media2/shows`, and set their root folder to `/data/media/shows`. **Do not move the files**: answer no, or leave "move files" off, because the files are already there. Then remove the old root folder, and check a series page for its new path.
- **Host names.** The download client, the indexers, and Seerr's links named the old containers. In every app they become `localhost`, with the port of the service: `localhost:8080` for qBittorrent, `localhost:8191` for FlareSolverr, and so on.

### Jellyfin

Jellyfin's libraries were at `/media`, `/media2`, and `/media3`. The new paths are `/data/media/movies` and `/data/media/shows`, so every library path must change.

The nixpkgs Jellyfin is version 12. The old one was 10.11. **The upgrade changes the database, and there is no way back.** So:

1. **Keep a full copy of the old data directory** (the config, the data, and the metadata), and do not touch it again.
2. **Remove the installed plugins** from the data directory that the new Jellyfin will use, before its first start. A plugin is built for one major version, so add the plugins back only after the migration, in versions that match 12.
3. **Rehearse on a copy first.** Start the new Jellyfin on a copy of the data directory, with the libraries pointed at the new paths, and see that it comes up. Do the real move only after that.
4. **Change the library paths** in the dashboard, under Libraries, for each library.
5. **Run a full library scan** after the paths change.
6. **Check the watch history** of the users, on a few titles that they have watched, before you retire the old server.

The move was done on 2026-12-30, from Jellyfin 10.11.6 to 12.4. These are the lessons:

- **The new Jellyfin removes every item whose path is outside a library, at its first start.** The scan adds them again under the new paths. It brought back about three quarters of the watched marks.
- **Replay the rest.** Match the old and new databases by user and by the path below `movies/` or `shows/`, and post each missing entry to `/UserItems/<id>/UserData`. That restored 1,086 of 1,087 watched marks and every resume point. So keep the old `jellyfin.db`.
- **Before the first start, change `/config/` to `/var/lib/jellyfin/`** in the `Path` columns of `BaseItems` and `BaseItemImageInfos` and in `BaseItems.Data`, or the artwork is lost. Set the library paths in `root/default/<library>/options.xml` and its `.mblink` files then too.
- **Intro Skipper's old timestamps do not carry over.** They are keyed by item id, and the new paths gave every item a new id. Install the plugin again from `https://intro-skipper.org/manifest.json`, which offers the version that matches the server. Move the old `data/introskipper` directory aside first, or the plugin imports the dead rows. Then run the task **Detect and Analyze Media Segments**. The plugin is state in `/var/lib/jellyfin`, and this repo does not declare it.

### qBittorrent

The native layout is `/var/lib/qBittorrent/qBittorrent/config` with `qBittorrent.conf` and `categories.json`, and `/var/lib/qBittorrent/qBittorrent/data` with `BT_backup`. The old container kept all of these in one directory, so sort them into the two directories.

The module **replaces `qBittorrent.conf`** at every start with its own settings, and keeps only the WebUI login from the old file. The old WebUI password still works. Everything else that the old file held, such as the speed limits and the categories' save paths inside it, is gone, and the module's settings apply. `categories.json` and `BT_backup` are kept as they are. qBittorrent resumes the torrents in `BT_backup`, and their save paths already match.

## Backups

btrbk makes a read-only snapshot of `/var/lib` every night at 03:15 in `/.snapshots`, and sends it incrementally to `/backup` on the HDD. A btrfs snapshot is atomic, so the SQLite databases are as consistent as after a power cut, and no app stops. The SSD keeps snapshots for 2 days. The HDD keeps 7 days of all, then 14 daily, 8 weekly, and 6 monthly ones.

- To back up now, run `sudo systemctl start btrbk-nas`, and read `journalctl -u btrbk-nas`.
- To list the backups, run `sudo btrbk -c /etc/btrbk/nas.conf list backups`.
- To restore an app, stop it, copy the files from `/backup/var-lib.<timestamp>/<path>` back to `/var/lib/<path>`, and start it. To restore all of `/var/lib` onto a new SSD, follow [Reinstall](#reinstall-and-keep-the-hdd).

The backup is on the same machine, in the same case. It protects against a bad change and a failed SSD, not against a fire or a theft. It also holds no media. Copy `/backup` off the host too.

## Limits

- **No incoming peers.** Mullvad has no port forwarding, so the host cannot take incoming connections for torrents. Do not open a torrent port.
- **A failed `/data` mount needs a reset.** When the drive is missing, the mount fails, and the apps that use `/data` do not start. After you fix it, run `sudo systemctl reset-failed`, because the failed attempts used up the mount's start limit, and then `sudo systemctl start data.mount` and the apps.
- **Only qBittorrent has a kill switch.** The whole host's internet traffic uses the exit node, but only qBittorrent's packets are rejected when it is gone. If the exit node goes away, the other apps fall back to the home address.
- **Backups and disk failures alert nobody.** btrbk, smartd, and the scrub write to the journal, and nothing sends a mail or a message. A failed backup, a failed scrub, or a SMART warning stays unseen until you read `journalctl -u btrbk-nas`, `journalctl -u smartd`, and `journalctl -u 'btrfs-scrub-*'`. Look at them now and then.
- **A deploy that touches a `/data` app rolls back while the HDD is missing.** The restarted unit cannot start without `/data`, the activation fails, and deploy-rs rolls the host back. To deploy anyway, run `deploy .#nas --auto-rollback false`. The new system then stays, the apps that need `/data` stay down until the drive is back, and deploy-rs reports the error. The flag is in deploy-rs 1.0.0, the version of the dev shell. A deploy that restarts none of those apps is not affected.
- **The exit node can be wrong for up to 5 minutes.** If the exit node is set by hand to a node that is not Mullvad, the traffic of the kill switch's users leaves there until the next timer run.
- **Not tested in the VM.** The iGPU, transcoding, torrents, the tailnet, a real Mullvad node, DNS through the tunnel, nixos-anywhere itself, and a Jellyfin upgrade from the old version. `vm-test-nas` and `vm-test-nas-reinstall` check the rest.

## The VM tests

`vm-test-nas` in `modules/checks/vm-test-nas.nix` uses disko's own install test on the real host. It partitions two virtual disks with the host's layout, installs the host onto them, boots it, and then checks:

- The mounts are btrfs, from the declared subvolumes, with the SSD's and the HDD's mounts on separate devices.
- Every app unit is active and answers on its port. From a LAN-side network namespace, Jellyfin's and Seerr's ports answer. For every other port, a counter at the end of the firewall's input chain sees the SYN, so the firewall refused it. The same counter shows that the firewall no longer refuses port 8080 when the test opens it, which a failed connection cannot show, because the kill switch rejects qBittorrent's replies anyway.
- A file that qBittorrent writes, with the unit's own user, group, and umask, can be hardlinked into `/data/media/shows` by Sonarr, and Jellyfin can read it.
- A process running as `qbittorrent` cannot reach a LAN peer over TCP or UDP, over IPv4 or IPv6, and another user can. A packet from any user whose source is in the tailnet's address ranges is rejected over the ordinary interface. The test removes the kill-switch table to show that the table is what blocks it, and it puts the table back to show that the block returns. Loopback works, and so does an interface named `tailscale0`, also with a tailnet source address. Jellyfin still answers a LAN client.
- qBittorrent stops when `nftables.service` stops, and does not start while `nftables.service` fails.
- The exit node script, with a fake `tailscale` and a local TLS stand-in for am.i.mullvad.net and for the second health check, does nothing before login, fails and never sets the VPS when there is no Mullvad node, moves from the VPS to Mullvad, leaves a healthy node alone, rotates away from a dead, offline, or out-of-country node, and honours the order of the countries and the priority. When Mullvad's checker gives no usable answer (an error, a page that is not JSON, JSON without the field, a refused connection), it changes nothing if the second server answers, and rotates if it does not. An answer of `false` always rotates.
- qBittorrent's declared settings are applied, a password set in the WebUI survives restarts, and a setting changed in the WebUI is reset. A `qBittorrent.conf` in the old format, with `WebUI\Username` and `WebUI\Password_PBKDF2` under `[Preferences]`, logs in with its old password after the unit starts, and the module's settings replace the rest of the file.
- The stalled-downloads unit, run for real against stand-ins for Sonarr and Radarr that record what they receive. A torrent is removed at the 12th strike with the exact query, a progress of 1% starts the count over, queued, paused, completed, and importing torrents, torrents with a disk error, and torrents added by hand are never removed, and a season pack gets one removal. A dead tunnel, a missing kill switch, an unavailable download client, and an app that does not answer add no strike, and one app that is down does not stop the other. The unit gets working keys from the real apps, and another user cannot read them.
- btrbk makes a snapshot of `/var/lib` and sends the first copy whole and the second one incrementally.
- A failing `/data` mount stops the apps from starting, and nothing is written into `/data` on the SSD.
- Jellyfin's `encoding.xml` has `qsv`.

`vm-test-nas-reinstall` in `modules/checks/vm-test-nas-reinstall.nix` runs the scripts that nixos-anywhere runs, built from the same disk layout, on two virtual disks. It does the default install, writes a file to `/data` and `/backup`, replaces the SSD with a blank one, runs the `format` script, restores `/var/lib` from the backup with the commands in [Reinstall](#reinstall-and-keep-the-hdd), and runs the `mount` script. It checks that both files survive on the same filesystem and that every mount is right. It then runs the default mode and checks that both files are gone.

The VM has no iGPU, no internet, and no tailnet, so none of those is tested. disko's test VM has 1 GB of memory, so the test turns on zram swap. Run them with `./scripts/verify.sh vm`. They need KVM.
