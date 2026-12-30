# Media stack

The media server and the apps that feed it. The `media-stack` feature lives in `modules/services/media-stack.nix`. It runs Jellyfin, Sonarr, Radarr, Prowlarr, Seerr, FlareSolverr, and qBittorrent as native NixOS services, with no containers. The [mullvad-exit-node feature](mullvad-exit-node.md) sets the exit node and the qBittorrent kill switch, and this feature imports it.

## Why the nas host uses it

- **One feature holds the shared parts.** All the apps share the group `media`, the directories on `/data`, and the umask. If each app set them, one change would miss an app, and a hardlink would fail.
- **Hardlinks keep a seeding torrent and the library on one copy.** Sonarr and Radarr hardlink a finished download into `/data/media`. That needs one filesystem and one subvolume for both, and a mode that the group can write. See [the nas host page](../hosts/nas.md).
- **The old paths stay.** The apps moved from containers that used `/data/downloads`, `/data/media/movies`, and `/data/media/shows`. The module keeps those paths, so the Radarr database works unchanged. Sonarr's second root folder and Jellyfin's libraries have to change. [The nas host page](../hosts/nas.md#move-the-state-from-the-old-containers) says how.
- **The whole host uses the Mullvad exit node, and only qBittorrent has a kill switch.** Once the exit node is set, every app's internet traffic leaves through it, except LAN traffic. qBittorrent is the one tunnel-only user: if the exit node is gone, its packets are rejected. The other apps are not covered. They fall back to the home address.

## What the module sets

| Setting | Effect |
|---|---|
| `users.groups.media.gid` | 1400. The shared group is `media`. `users.users.qbittorrent.uid` is also 1400, so the files that the apps own keep their owner after a reinstall. `services.sonarr.group`, `services.radarr.group`, and `services.qbittorrent.group` are `media`. |
| `users.users.jellyfin.extraGroups` | `media`, to read the library, and `render`, to open `/dev/dri/renderD128`. |
| `nixlab.mullvadExitNode.tunnelOnlyUsers` | `qbittorrent`. The kill switch rejects its traffic over any interface except loopback and `tailscale0`. |
| `services.sonarr.enable` | Sonarr on port 8989. `services.radarr.enable` is Radarr on 7878, `services.prowlarr.enable` is Prowlarr on 9696, `services.seerr.enable` is Seerr on 5055, and `services.flaresolverr.enable` is FlareSolverr on 8191. They keep the default ports. There is no Unpackerr. [Bazarr](bazarr.md), [Recyclarr](recyclarr.md) and [stalled-downloads](stalled-downloads.md) are their own features. |
| `systemd.services.sonarr.serviceConfig.UMask` | `0002`, forced, because the nixpkgs module sets `0022` without `mkDefault`. `radarr.serviceConfig.UMask` is the same, and `qbittorrent.serviceConfig.UMask` is `0002`. A file that one app writes is then group-writable, and the other apps can hardlink and move it. The kernel's `protected_hardlinks` allows a hardlink only to a file that the user can read and write. |
| `systemd.services.media-dirs.serviceConfig.ExecStart` | Makes `/data/media/movies`, `/data/media/shows`, `/data/downloads`, and `/data/downloads/incomplete` with mode 2775 and group `media`. `/data` is a `nofail` mount, so `tmpfiles` would create these directories on the SSD when the drive is missing. This one-shot has `media-dirs.unitConfig.RequiresMountsFor` set to `/data`, so it fails when the drive is missing, and it makes nothing. Its `serviceConfig.Type` is `oneshot` and `serviceConfig.RemainAfterExit` is on. `media-dirs.wantedBy` is `multi-user.target`, and `media-dirs.description` describes it. |
| `systemd.services.sonarr.requires` | `media-dirs.service`. Jellyfin, Radarr, and qBittorrent get the same, as `jellyfin.requires`, `radarr.requires`, and `qbittorrent.requires`. `sonarr.after`, `radarr.after`, `jellyfin.after`, and `qbittorrent.after` order them after it. `sonarr.unitConfig.RequiresMountsFor`, `radarr.unitConfig.RequiresMountsFor`, `jellyfin.unitConfig.RequiresMountsFor`, and `qbittorrent.unitConfig.RequiresMountsFor` are `/data`. When the mount stops or fails, the apps that use it stop or do not start. |
| `systemd.services.qbittorrent.after` | Also lists `tailscaled.service` and `nftables.service`. |
| `systemd.services.qbittorrent.requires` | `nftables.service`, which loads the kill switch. qBittorrent does not start when that unit fails, and it stops when that unit stops. Without it, a torrent could leave over the LAN. |
| `systemd.services.qbittorrent.serviceConfig.ExecStartPre` | One step before the nixpkgs module's step and one after it. The nixpkgs module copies `serverConfig` over `qBittorrent.conf` on every start. The first step saves the WebUI user name and password hash from the current file to `webui-credentials` next to it. The second step puts them back into `[WebUI]`. So a password set in the WebUI, or one that came in a migrated config, survives a restart and a deploy, and no password is in the repo. qBittorrent 5 stores them as `Username` and `Password_PBKDF2` in `[WebUI]`. The first step also reads the older `WebUI\Username` and `WebUI\Password_PBKDF2` in `[Preferences]`. |
| `services.qbittorrent.enable` | qBittorrent on its WebUI port 8080. |
| `services.qbittorrent.serverConfig.LegalNotice.Accepted` | The legal notice is accepted. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.Interface` | `tailscale0`, and `Session.InterfaceName` is the same. qBittorrent binds to the tunnel. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.Port` | 6881. The port is not open in the firewall, because Mullvad has no port forwarding. `Network.PortForwardingEnabled` is off, so no UPnP, and `Session.LSDEnabled` is off, so no local peer discovery. |
| `services.qbittorrent.serverConfig.Network.PortForwardingEnabled` | `false`. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.LSDEnabled` | `false`. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.DefaultSavePath` | `/data/downloads`. `Session.TempPathEnabled` is on, and `Session.TempPath` is `/data/downloads/incomplete`. `Session.DisableAutoTMMByDefault` is off, so automatic torrent management is on. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.TempPath` | `/data/downloads/incomplete`. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.TempPathEnabled` | `true`. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.DisableAutoTMMByDefault` | `false`. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.Preallocation` | `true`. qBittorrent reserves the full size of each file before it downloads. A torrent that is written sparsely fragments on a btrfs hard drive, and the fragments make every later read and the scrub slower. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.QueueingSystemEnabled` | On. `Session.MaxActiveDownloads` is 8, `Session.MaxActiveUploads` is 8, and `Session.MaxActiveTorrents` is 15. `Session.IgnoreSlowTorrentsForQueueing` is on, so a slow torrent does not hold a slot. |
| `services.qbittorrent.serverConfig.BitTorrent.Session.GlobalMaxRatio` | 2. `Session.GlobalMaxSeedingMinutes` is 240, and `Session.ShareLimitAction` is `Stop`. A torrent stops at ratio 2 or after 4 hours, whichever comes first. |
| `services.qbittorrent.serverConfig.BitTorrent.ExcludedFileNamesEnabled` | On, with `Session.ExcludedFileNames` set to `*.exe, *.scr, *.bat, *.cmd, *.lnk, *.zipx, *.msi, *.vbs, *.js`. qBittorrent skips these files. |
| `services.qbittorrent.serverConfig.WebUI.ServerDomains` | The host name and `localhost`, not `*`, written in quotes, because an unquoted semicolon starts a comment in `qBittorrent.conf` and drops the rest. Open the WebUI as `http://nas:8080`. `WebUI.LocalHostAuth` is on, so the WebUI asks for a password on localhost too. |
| `services.jellyfin.enable` | Jellyfin on port 8096. `services.jellyfin.forceEncodingConfig` writes `encoding.xml` on every start, so these settings win over the dashboard. |
| `services.jellyfin.hardwareAcceleration.type` | `qsv`, with `hardwareAcceleration.enable` on and `hardwareAcceleration.device` set to `/dev/dri/renderD128`. The CPU's iGPU does Quick Sync. |
| `services.jellyfin.transcoding.hardwareDecodingCodecs.h264` | Hardware decoding for H.264, and for `hardwareDecodingCodecs.hevc`, `hardwareDecodingCodecs.hevc10bit`, `hardwareDecodingCodecs.vp9`, `hardwareDecodingCodecs.av1`, `hardwareDecodingCodecs.mpeg2`, and `hardwareDecodingCodecs.vc1`. |
| `services.jellyfin.transcoding.enableHardwareEncoding` | On. `hardwareEncodingCodecs.hevc` is on, and `hardwareEncodingCodecs.av1` is off, because this GPU cannot encode AV1. Intel low-power encoding stays off. |
| `services.jellyfin.transcoding.throttleTranscoding` | On, and `transcoding.enableToneMapping` is on. |
| `systemd.services.jellyfin.environment.LIBVA_DRIVER_NAME` | `iHD`, the driver of `intel-media-driver`, so that VA-API does not fall back to the old one. |
| `hardware.graphics.enable` | Turns on the graphics stack. `hardware.graphics.extraPackages` adds `intel-media-driver`, `vpl-gpu-rt`, and `intel-compute-runtime`. |
| `networking.firewall.allowedTCPPorts` | 5055 and 8096, and `networking.firewall.allowedUDPPorts` is 7359. Only Jellyfin and Seerr are open on the LAN: Jellyfin with its web port and its client discovery port, and Seerr with its web port, so that Wholphin on the TV can send requests. Everything else is reachable only over `tailscale0`, which the [tailscale feature](tailscale.md) trusts. |
| `systemd.services.flaresolverr.serviceConfig.MemoryMax` | 1 GB. Its Chromium leaks memory, and an unbounded container once hung the old host. systemd kills it at the limit, and the unit restarts. |

## What the module does not set

- **No password and no API key.** Set the qBittorrent WebUI password, and add the API keys of Sonarr, Radarr, and Prowlarr, in each app. They live in the apps' state in `/var/lib`.
- **No library, download client, or indexer setup.** Configure these in the apps. The apps' databases hold them, and [btrbk](../hosts/nas.md) backs them up.
- **No incoming peers.** Mullvad has no port forwarding. Seeding works only for peers that the host connects to.
- **No open ports for the web apps.** Reach Sonarr, Radarr, Prowlarr, Seerr, FlareSolverr, and qBittorrent over the tailnet.
- **No Intel low-power encoding.** It needs HuC firmware setup, and this GPU does not need it.

## What depends on the media stack

- **The old containers' state.** The paths `/data/downloads`, `/data/media/movies`, and `/data/media/shows` must stay as they are, because the app databases name them. [The nas host page](../hosts/nas.md) has the migration steps.
- **The `nas` host.** It imports this feature and the [mullvad-exit-node feature](mullvad-exit-node.md), and it provides the `/data` mount and the `media` directories' disk.
- **The VM tests.** `vm-test-nas` boots the host and checks the units, the ports, the firewall, the hardlink, the kill switch, the qBittorrent settings, password, and old-format login, the unit's reaction to a missing `/data` or a failing nftables, Jellyfin's `encoding.xml`, and the [stalled-downloads](stalled-downloads.md) unit. `vm-test-nas-reinstall` checks that a reinstall keeps the HDD. The VM has no iGPU, no internet, and no tailnet, so it cannot check transcoding, torrents, or the exit node.

## Common tasks

- To set the qBittorrent password, follow [the nas host page](../hosts/nas.md#set-the-qbittorrent-password).
- To see an app's log, run `journalctl -u sonarr` and use the unit name in place of `sonarr`.
- To point Sonarr and Radarr at qBittorrent, use host `localhost`, port 8080, and the WebUI user and password.
- To check that qBittorrent leaves through Mullvad, run `sudo -u qbittorrent curl -s https://am.i.mullvad.net/json`. Any other user gets the same answer while the exit node is up.
- To change a setting that this module owns, change the module. qBittorrent and the Jellyfin encoding settings are written again on every start, so a change in the WebUI or the dashboard does not stay.
