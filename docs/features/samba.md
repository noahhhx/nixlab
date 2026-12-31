# Samba

Shares two folders of `/data` over SMB, so that a computer or a phone on the tailnet can open them as a network drive. The module is `modules/services/samba.nix`.

## Why

Files such as documents and photos need a place on the NAS that every device can reach. SMB is built into Windows, KDE, and Android file managers, so they need no extra software. The shares are reachable only over the tailnet.

## What the module sets

| Setting | Effect |
|---|---|
| `services.samba.enable` | Samba's `smbd`, on port 445. |
| `services.samba.nmbd.enable` | Off. NetBIOS name lookup is not needed, because the tailnet has DNS. `winbindd.enable` is off too. |
| `services.samba.openFirewall` | Off. The firewall trusts `tailscale0`, so SMB works on the tailnet and is closed to the LAN. |
| `settings.files.path` | `/data/files`, read-write (`files.read only` is `no`), for `noah` only (`files.valid users`). |
| `settings.media.path` | `/data/media`, read only (`media.read only` is `yes`), for `noah` only (`media.valid users`). |
| `samba-files-dir.serviceConfig.ExecStart` | Makes `/data/files` a btrfs subvolume if it is missing, and sets its owner to `noah:users` and its mode to `0700`. It never changes what is inside. If `/data/files` is a plain directory, it fails and says so. `serviceConfig.Type` is `oneshot` and `serviceConfig.RemainAfterExit` is on, with `samba-files-dir.description` and `samba-files-dir.wantedBy`. |
| `samba-files-dir.unitConfig.RequiresMountsFor` | `/data`, so nothing is written to the SSD when the drive is missing. `samba-smbd.requires` and `samba-smbd.after` name this unit, and `samba-smbd.unitConfig.RequiresMountsFor` is `/data`. |

The global settings, under `services.samba.settings.global`:

- `services.samba.settings.global.server min protocol` is `SMB3`. Old, weak versions of the protocol are refused.
- `services.samba.settings.global.map to guest` is `never`, so there is no guest access. `invalid users` keeps the nixpkgs default, `root`.
- `services.samba.settings.global.load printers` is `no`, with `services.samba.settings.global.printcap name` set to `/dev/null` and `services.samba.settings.global.disable spoolss` set to `yes`. No printers are shared.

## What the module does not set

- **The password.** It is not in the repo. See [Common tasks](#common-tasks).
- **A web interface.** There is none.
- **Snapshots.** The [nas host](../hosts/nas.md#backups) makes them, in `modules/hosts/nas.nix`.
- **Guests, other users, or write access to media.** Sonarr and Radarr own the library.

## What depends on it

Nothing. The `media` share shows the library that the [media-stack](media-stack.md) feature fills. The snapshots of `/data/files` are made by btrbk on the host.

## Common tasks

- **Set the password.** SMB has its own password, apart from the SSH key. Run it once, and again to change it: `sudo smbpasswd -a noah`. It lives in `/var/lib/samba`, which the nightly backup copies.
- **Connect from KDE.** In Dolphin, open `smb://nas/files`.
- **Connect from Windows.** In Explorer, open `\\nas\files`. Sign in as `noah` with the SMB password.
- **Connect from Android.** Use a file manager that speaks SMB, such as Solid Explorer or CX File Explorer. Add a network location with host `nas`, share `files`, and user `noah`. The phone must be on the tailnet.
- **Restore a file.** btrbk snapshots `/data/files` every night at 03:15 into `/backup`, and keeps 14 daily and 8 weekly ones. List them with `ls /backup`, and copy the file back:

  ```sh
  ls /backup
  sudo cp -a /backup/files.<timestamp>/<path> /data/files/<path>
  ```

  The snapshots are read-only.
- **Know the limit.** The snapshots are on the same disk as the files. They undo a deleted or changed file, but they are not a backup against a dead drive.
- **Check it.** `systemctl status samba-smbd` and `journalctl -u samba-smbd`. `sudo smbclient -L localhost -U noah` lists the shares.
