# Bazarr

Finds subtitles for the library of Sonarr and Radarr, and writes them next to the videos. The module is `modules/services/bazarr.nix`.

## Why

Bazarr fills in the English subtitles that a video lacks: forced ones for the foreign parts of an English film, and full ones for foreign audio. The connection to both apps is declared, so a reinstall needs no clicks for it.

## What the module sets

| Setting | Effect |
|---|---|
| `services.bazarr.enable` | Bazarr on port 6767, with its data in `/var/lib/bazarr`. |
| `services.bazarr.group` | `media`, the group that owns the library. |
| `settings.general.use_sonarr` | On, with `general.use_radarr`. `general.use_embedded_subs` counts tracks inside the video as existing subtitles. |
| `settings.sonarr.ip` | `127.0.0.1`, with the app's own `sonarr.port`. `radarr.ip` and `radarr.port` do the same. |
| `settings.sonarr.apikey._secret` | The key file from [arr-keys](arr-keys.md). `radarr.apikey._secret` does the same. |
| `bazarr.requires` | `arr-keys.service` and `media-dirs.service`, ordered by `bazarr.after`. |
| `bazarr.unitConfig.RequiresMountsFor` | `/data`, so Bazarr does not start without the drive. |
| `bazarr.serviceConfig.UMask` | `0002`, so the group can write. |

These settings override the web UI at every start.

## What the module does not set

- **Login, providers, and language profile.** They live in Bazarr's own state. See [Common tasks](#common-tasks).
- **An open port.** The web UI is reachable only over the tailnet.

## What depends on it

Nothing. Bazarr itself needs the [media-stack](media-stack.md) feature on the same host. Jellyfin shows a new subtitle after a library scan.

## Common tasks

- **Set up.** Open `http://nas:6767`. Set a login, because without one anyone on the tailnet has full access. Add providers, such as OpenSubtitles.com, SubDL, or SubSource. Create the profile below, and make it the default for series and movies.
- **Create the language profile.** Add English twice:

  | Row | Audio condition |
  |---|---|
  | Forced | Include only when the audio is English |
  | Normal | Exclude when the audio is English |

  Do not request forced subtitles for foreign audio. Jellyfin prefers an external file, so the forced one would replace the full track.
- **Check the connection.** The status page shows the Sonarr and Radarr versions. The log is in `journalctl -u bazarr`.
- **Load a changed API key, or start after `arr-keys` failed.** Run `sudo systemctl restart bazarr`.
