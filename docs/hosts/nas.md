# nas

The media server. It runs the [media stack](../features/media-stack.md) with [Bazarr](../features/bazarr.md), [Recyclarr](../features/recyclarr.md), and [stalled-downloads](../features/stalled-downloads.md), shares files over SMB with [Samba](../features/samba.md), and sends its internet traffic through a [Mullvad exit node](../features/mullvad-exit-node.md). The host file is `modules/hosts/nas.nix`.

| Hardware | |
|---|---|
| CPU | Intel i3-12100, with Quick Sync on the UHD 730 |
| Board | B760M-K D4, 2.5 GbE |
| Memory | 16 GB DDR4 |
| SSD | 250 GB SATA, for the system |
| HDD | 8 TB IronWolf, for media and backups |

## Disks

disko partitions both disks at install time. Everything but `/boot` is btrfs.

| Disk | Subvolume | Mount |
|---|---|---|
| SSD | EFI partition, 1 GB | `/boot` |
| SSD | `rootfs` | `/` |
| SSD | `nix` | `/nix` |
| SSD | `var-lib` | `/var/lib`, the state of every app |
| SSD | `snapshots` | `/.snapshots` |
| HDD | `data` | `/data`, downloads and media |
| HDD | `data/files` | `/data/files`, Noah's files, made by `samba-files-dir` |
| HDD | `backup` | `/backup` |

- **`/data` is one subvolume for downloads and media**, because a hardlink cannot cross two. Do not split it. `/data/files` is a second, nested one, so that its snapshots hold no media. disko makes subvolumes only at install, so `samba-files-dir` makes it on a host that is already installed.
- **The host boots without the HDD.** The apps that use `/data` then stay down, and nothing is written to the SSD.
- **Health checks.** btrfs scrubs `/` and `/data` monthly. smartd runs a short test daily at 02:00 and a long one on Sundays at 03:00.

## Backups

btrbk snapshots `/var/lib` every night at 03:15 and sends the changes to `/backup`. The SSD keeps 2 days. The HDD keeps everything for 7 days, then 14 daily, 8 weekly, and 6 monthly copies.

btrbk also snapshots `/data/files` every night into `/backup`, with no copy elsewhere. It keeps 14 daily and 8 weekly snapshots. If `/data` is missing, the run still backs up `/var/lib`, and reports the missing subvolume.

The backup covers app state and files, not media, and it stays in the same machine. The snapshots of `/data/files` are on the same disk as the files, so they undo a deleted file, but they are not a backup against a dead drive.

- Back up now: `sudo systemctl start btrbk-nas`
- List the backups: `sudo btrbk -c /etc/btrbk/nas.conf list backups`
- Restore a file from `/data/files`: copy it from `/backup/files.<timestamp>/`. See [Samba](../features/samba.md#common-tasks).
- Restore an app: stop it, copy its files from `/backup/var-lib.<timestamp>/` to `/var/lib/`, and start it.

## Install

> [!WARNING]
> This erases **both disks**, media and backups included. To keep the HDD, follow [Reinstall and keep the HDD](#reinstall-and-keep-the-hdd).

Follow [add-a-host.md](../add-a-host.md) with these differences:

1. **Set the disk names**, `ssdId` and `hddId` in `modules/hosts/nas.nix`. Use the `wwn-...` name from `/dev/disk/by-id`, because the `ata-...` name holds the serial number. The SSD has no `wwn-...` name, so `ssdId` names its SATA port from `/dev/disk/by-path`. Check that it is still on that port.
2. **Install** with `--flake .#nas` and `modules/hosts/_facts/nas.nix`. If disko stops with "NTFS signature is missing", continue with steps 2 and 4 of [the reinstall](#reinstall-and-keep-the-hdd).
3. **Grant the Mullvad add-on** to the device in the Tailscale admin console, after it joins the tailnet.
4. **Deploy** with `deploy .#nas`.
5. **Start the units that need API keys**, if Sonarr and Radarr took over two minutes to create them: `sudo systemctl start recyclarr bazarr`.

Then [check the tunnel](#check-the-tunnel) and [set up the apps](#app-setup).

## Check the tunnel

1. `tailscale status` must mark a Mullvad peer with `exit node`. The timer picks one within 5 minutes.
2. `sudo -u qbittorrent curl -s https://am.i.mullvad.net/json` must say `"mullvad_exit_ip": true`.
3. `tailscale dns status` must show no LAN resolver, such as the router, or tracker names can leak to the ISP. Set the DNS servers in the Tailscale admin console.

## App setup

These settings live in each app's state, so a restored `/var/lib` already has them. The [ports](../features/media-stack.md) are open on the tailnet.

**qBittorrent.** It logs a temporary password at each start until you set one. Log in at `http://nas:8080` as `admin`, and change it under Tools, Options, WebUI:

```sh
journalctl -u qbittorrent | grep -i 'temporary password'
```

**Sonarr and Radarr**

- Root folder: `/data/media/shows` in Sonarr, `/data/media/movies` in Radarr.
- Download client: qBittorrent at `localhost:8080`, with the WebUI login.
- Failed Download Handling: **Redownload** on, which is the default.
- Every indexer: **Fail Downloads** set to Executables and Potentially Dangerous, and **Reject Blocklisted Torrent Hashes While Grabbing** on. A new indexer starts without Fail Downloads.

**Prowlarr**

- FlareSolverr at `http://localhost:8191`.
- Settings, Apps: the same blocklisted hash option on, for both apps.

**Jellyfin**

- Libraries: `/data/media/shows` and `/data/media/movies`.
- Playback: hardware acceleration shows Intel QuickSync. Play something that needs a transcode to test it.
- Each user, under Playback and Subtitles: subtitle mode Smart, and both languages English. Turn off **Play default audio track regardless of language** and **Set subtitle track based on previous item**.

Smart mode shows forced subtitles on English audio and full subtitles on any other. An audio track with no language counts as foreign, so tag it.

**Bazarr.** Follow [its page](../features/bazarr.md#common-tasks).

**Samba.** Set the SMB password once with `sudo smbpasswd -a noah`, then connect as in [its page](../features/samba.md#common-tasks).

## Reinstall and keep the HDD

Use this for a new SSD or a clean system. `/data` and `/backup` stay.

> [!WARNING]
> Pass `--disko-mode` exactly as shown. Without it, nixos-anywhere **erases every disk**.

1. **Boot the installer ISO** with the new SSD and the HDD fitted. Set `ssdId` as in [Install](#install), and leave `hddId`.
2. **Format the new SSD.** The `format` mode creates only what is missing, so it leaves the HDD:

   ```sh
   nixos-anywhere \
   	--flake .#nas \
   	--generate-hardware-config nixos-generate-config modules/hosts/_facts/nas.nix \
   	--disko-mode format --phases kexec,disko \
   	--target-host root@<ip>
   ```

3. **Restore `/var/lib`**, or skip this to start with empty apps. Log in with `ssh root@<ip>`, and use the newest `<timestamp>` that `ls` shows:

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

4. **Mount, install, and reboot.** Do not reboot before this step. If you did, repeat step 2.

   ```sh
   nixos-anywhere \
   	--flake .#nas \
   	--generate-hardware-config nixos-generate-config modules/hosts/_facts/nas.nix \
   	--disko-mode mount --phases disko,install,reboot \
   	--target-host root@<ip>
   ```

5. **Commit `ssdId` and the facts file.** Update the [SSH host key and age key](../features/ssh.md#common-tasks), then run `deploy .#nas`. If you did not restore `/var/lib`, [rejoin the tailnet](../features/tailscale.md#common-tasks).

## Replace the HDD

> [!WARNING]
> This erases the drive in `HDD`. Check its size with `lsblk` first.

Do not use nixos-anywhere for this, because it erases the SSD. Give the drive the layout that the host expects:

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

## Limits

- **Only qBittorrent and stalled-downloads have a kill switch.** Without the exit node, the other apps use the home address.
- **Nothing sends alerts.** Check the backups, the disks, and the scrubs in `journalctl -u btrbk-nas`, `journalctl -u smartd`, and `journalctl -u 'btrfs-scrub-*'`.
- **SMB is for the tailnet only.** The LAN cannot reach port 445, and `noah` is the only user. The `media` share is read only.
- **A failed `/data` mount needs a reset.** Fix the drive, then run `sudo systemctl reset-failed` and `sudo systemctl start data.mount`, and start the apps.
- **A deploy that restarts a `/data` app rolls back while the HDD is missing.** To deploy anyway, run `deploy .#nas --auto-rollback false`.

## Tests

`./scripts/verify.sh vm` runs both. They need KVM.

- **`vm-test-nas`** installs the real host onto virtual disks and boots it. It checks the mounts, the apps, the firewall, hardlinks, the kill switch, the exit node script, stalled-downloads, the backups, and a missing HDD, and Samba with a real SMB client: the shares, the refused guests and wrong passwords, the closed LAN port, and the snapshot of `/data/files`.
- **`vm-test-nas-reinstall`** replaces the SSD, restores `/var/lib`, and proves that the HDD's files survive.

The VM has no GPU, internet, or tailnet, so transcoding, torrents, and a real Mullvad node are not tested.
