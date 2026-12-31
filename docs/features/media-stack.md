# Media stack

Jellyfin and the apps that feed it, as native NixOS services. The module is `modules/services/media-stack.nix`.

| App | Port | Reachable from |
|---|---|---|
| Jellyfin | 8096 | LAN and tailnet |
| Seerr | 5055 | LAN and tailnet |
| Sonarr | 8989 | Tailnet |
| Radarr | 7878 | Tailnet |
| Prowlarr | 9696 | Tailnet |
| FlareSolverr | 8191 | Tailnet |
| qBittorrent | 8080 | Tailnet |

## Why

- **Shared storage.** Sonarr and Radarr hardlink finished downloads into the library, so a seeding torrent takes no extra space. That needs one subvolume, one group, and one umask, which this feature sets for every app.
- **Private torrents.** qBittorrent can send traffic only through the [Mullvad exit node](mullvad-exit-node.md).

## What the module sets

### Files and users

| Setting | Effect |
|---|---|
| `users.groups.media.gid` | 1400, the shared group. `users.qbittorrent.uid` is 1400 too. Fixed ids keep file ownership across a reinstall. |
| `services.sonarr.group` | `media`, as are `services.radarr.group` and `services.qbittorrent.group`. |
| `users.jellyfin.extraGroups` | `media` for the library, and `render` for the GPU. |
| `sonarr.serviceConfig.UMask` | `0002` for Sonarr, Radarr, and qBittorrent, so each app can hardlink and move the others' files. |
| `media-dirs.serviceConfig.ExecStart` | Creates `/data/media/{movies,shows}` and `/data/downloads/incomplete`, owned by `media`. |
| `media-dirs.serviceConfig.Type` | `oneshot`, with `serviceConfig.RemainAfterExit`, `media-dirs.wantedBy`, and `media-dirs.description`. |
| `sonarr.unitConfig.RequiresMountsFor` | `/data`, for `media-dirs` and every app that uses it. Without the drive they do not start, so nothing lands on the SSD. |
| `sonarr.requires` | `media-dirs.service`, ordered by `sonarr.after`. The same goes for `radarr.requires`, `radarr.after`, `jellyfin.requires`, `jellyfin.after`, `qbittorrent.requires`, and `qbittorrent.after`. |

### Apps and network

| Setting | Effect |
|---|---|
| `services.sonarr.enable` | Runs Sonarr. `services.radarr.enable`, `services.prowlarr.enable`, `services.seerr.enable`, and `services.flaresolverr.enable` run the others. |
| `flaresolverr.serviceConfig.MemoryMax` | 1 GB, because its Chromium leaks memory. |
| `networking.firewall.allowedTCPPorts` | 8096 for Jellyfin and 5055 for Seerr. |
| `networking.firewall.allowedUDPPorts` | 7359, for Jellyfin's client discovery. |

### qBittorrent

The settings are written again at every start. Only the WebUI login survives from the previous file.

| Setting | Effect |
|---|---|
| `services.qbittorrent.enable` | Runs qBittorrent, with `LegalNotice.Accepted`. |
| `mullvadExitNode.tunnelOnlyUsers` | `qbittorrent`, which puts it behind the kill switch. |
| `qbittorrent.requires` | Also `nftables.service`, so it never runs without the kill switch. |
| `qbittorrent.serviceConfig.ExecStartPre` | Carries the WebUI user name and password hash across the rewrite. Reads the older `[Preferences]` format too. |
| `Session.Interface` | `tailscale0`, with `Session.InterfaceName`. |
| `Session.Port` | 6881, closed in the firewall. |
| `Network.PortForwardingEnabled` | Off, as is `Session.LSDEnabled`: no UPnP and no local peer discovery. |
| `Session.DefaultSavePath` | `/data/downloads`. `Session.TempPathEnabled` puts unfinished files in `Session.TempPath`, `/data/downloads/incomplete`. |
| `Session.DisableAutoTMMByDefault` | Off, so torrents are managed by category. |
| `Session.Preallocation` | On, to avoid fragments on btrfs. |
| `Session.QueueingSystemEnabled` | `Session.MaxActiveDownloads` 8, `Session.MaxActiveUploads` 8, `Session.MaxActiveTorrents` 15. `Session.IgnoreSlowTorrentsForQueueing` leaves slow torrents out of the count. |
| `Session.GlobalMaxRatio` | 2. With `Session.GlobalMaxSeedingMinutes` 240, `Session.ShareLimitAction` stops a torrent at whichever comes first. |
| `BitTorrent.ExcludedFileNamesEnabled` | Skips the executables and scripts in `Session.ExcludedFileNames`. |
| `WebUI.ServerDomains` | The host name and `localhost`. `WebUI.LocalHostAuth` asks for the password on localhost too. |

### Jellyfin

| Setting | Effect |
|---|---|
| `services.jellyfin.enable` | Runs Jellyfin. `jellyfin.forceEncodingConfig` writes the encoding settings at every start, over the dashboard's. |
| `hardwareAcceleration.enable` | Intel Quick Sync: `hardwareAcceleration.type` is `qsv`, on `hardwareAcceleration.device` `/dev/dri/renderD128`. |
| `hardwareDecodingCodecs.h264` | Also `hardwareDecodingCodecs.hevc`, `hardwareDecodingCodecs.hevc10bit`, `hardwareDecodingCodecs.vp9`, `hardwareDecodingCodecs.av1`, `hardwareDecodingCodecs.mpeg2`, and `hardwareDecodingCodecs.vc1`. |
| `transcoding.enableHardwareEncoding` | On, with `hardwareEncodingCodecs.hevc`. `hardwareEncodingCodecs.av1` is off, because the GPU cannot encode it. |
| `transcoding.enableToneMapping` | On, as is `transcoding.throttleTranscoding`. |
| `hardware.graphics.enable` | The GPU stack, with the Intel drivers in `graphics.extraPackages`. |
| `jellyfin.environment.LIBVA_DRIVER_NAME` | `iHD`, the current Intel driver. |

## What the module does not set

- **App state.** Passwords, API keys, libraries, and indexers live in `/var/lib`, which [btrbk](../hosts/nas.md#backups) backs up. [App setup](../hosts/nas.md#app-setup) lists what to enter.
- **Incoming peers.** Mullvad has no port forwarding, so qBittorrent only connects out.

## What depends on it

- [Bazarr](bazarr.md), [Recyclarr](recyclarr.md), and [stalled-downloads](stalled-downloads.md) work on its apps.
- The app databases name `/data/downloads`, `/data/media/movies`, and `/data/media/shows`, so those paths must not change.

## Common tasks

- Read a log: `journalctl -u sonarr`, or any other unit name.
- Check qBittorrent's exit address: `sudo -u qbittorrent curl -s https://am.i.mullvad.net/json`
- Change a qBittorrent or encoding setting: edit the module. A change in the WebUI or the dashboard is lost at the next start.
