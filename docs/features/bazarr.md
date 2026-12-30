# Bazarr

Bazarr finds subtitles for the movies and series that Radarr and Sonarr manage, and writes them next to the video files. The `bazarr` feature lives in `modules/services/bazarr.nix`. The `nas` host uses it with the [media-stack feature](media-stack.md).

## Why the nas host uses it

- **English subtitles only for foreign speech.** Bazarr can look for forced subtitles, which cover only the parts of a film where someone speaks another language. Jellyfin picks the track, and Bazarr fills in the ones that are missing.
- **It reads the library from the apps.** Bazarr asks Sonarr and Radarr what exists, so no folder is set up twice.
- **The wiring is in git.** The connection to both apps and the choice of what to use are declared, so a reinstall needs no clicks for them.

## What the module sets

| Setting | Effect |
|---|---|
| `services.bazarr.enable` | Runs Bazarr on port 6767, with its data in `/var/lib/bazarr`. |
| `services.bazarr.group` | `media`, so that files that Bazarr writes in `/data/media` belong to the group that Jellyfin, Sonarr and Radarr share. The user is `bazarr`. |
| `services.bazarr.settings.general.use_sonarr` | `true`. `general.use_radarr` and `general.use_embedded_subs` are `true` too. The last one makes Bazarr count a subtitle track inside the video file as a subtitle that exists. |
| `services.bazarr.settings.sonarr.ip` | `127.0.0.1`, and `sonarr.port` is the port that `services.sonarr.settings.server.port` sets. `radarr.ip` and `radarr.port` are the same for Radarr. |
| `services.bazarr.settings.sonarr.apikey._secret` | A file under `/run/arr-keys`, which the [arr-keys feature](arr-keys.md) writes. `radarr.apikey._secret` is the same for Radarr. The nixpkgs module loads the file with `LoadCredential`, so the key is in neither the repo nor the Nix store. |
| `systemd.services.bazarr.requires` | `arr-keys.service`, which reads the keys before each start, and `media-dirs.service`. `bazarr.after` orders the start after both. |
| `systemd.services.bazarr.unitConfig.RequiresMountsFor` | `/data`. A missing drive keeps Bazarr from starting, so it never writes subtitles to the SSD. |
| `systemd.services.bazarr.serviceConfig.UMask` | `0002`, as for Sonarr and Radarr. The nixpkgs module sets none, and the default would leave the group unable to write. |

The nixpkgs module turns `settings` into `DYNACONF_*` environment variables. They override what the web UI saved, so a change of these settings in the UI does not last past a restart.

## What the module does not set

- **No language profile.** The profile lives in Bazarr's database. [Common tasks](#common-tasks) has its two rows.
- **No subtitle providers.** The providers and their accounts are in the web UI too. For English forced subtitles, use OpenSubtitles.com, SubDL, or SubSource. Each one needs an account or an API key.
- **No login for the web UI.** Set one in the web UI. Without one, anyone who can reach the port has full access.
- **No open port.** Port 6767 is reachable over `tailscale0`, which the tailscale feature trusts, and not from the LAN.
- **No fixed user id.** `bazarr` gets an id when the host first activates it, as Sonarr and Radarr do.

## What depends on Bazarr

- **The media stack.** The module needs `media-dirs.service` and the `media` group, and the host must import `media-stack`.
- **The apps' keys.** [arr-keys](arr-keys.md) must have read both keys. On a fresh host, it waits up to two minutes for Sonarr and Radarr to write them. Bazarr requires it and does not start again by itself, so if the wait runs out, run `sudo systemctl start bazarr` after both apps run.
- **Jellyfin.** Jellyfin lists a `.srt` file next to a video as a subtitle track after a library scan. Which track plays is a setting in Jellyfin, not here.
- **The internet.** Providers are online services. `vm-test-nas` has none, so it checks that Bazarr signs in to the apps and can write a file, not that it finds a subtitle.

## Common tasks

- To set up Bazarr after a deploy, open `http://nas:6767` over the tailnet. Set a login, add providers, and make the language profile below the default for series and movies.
- To make the language profile, add English twice. Set one row to forced, and include it only when the audio is English. Set the other row to normal, and exclude it when the audio is English. Do not ask for forced subtitles on foreign audio. Jellyfin prefers an external file, so a forced file would replace the full track.
- To check the connection, read Bazarr's status page, which shows the Sonarr and Radarr versions, or run `journalctl -u bazarr`.
- To use a new key after a change in an app, run `sudo systemctl restart bazarr`. That runs `arr-keys` first.
