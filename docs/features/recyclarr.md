# Recyclarr

Syncs quality profiles and custom formats from the [TRaSH guides](https://trash-guides.info) into Sonarr and Radarr every day. The module is `modules/services/recyclarr.nix`.

## Why

The quality rules live in git instead of the apps' databases, and a daily sync picks up the guide's changes.

## What the module sets

| Setting | Effect |
|---|---|
| `services.recyclarr.enable` | Syncs once a day. |
| `radarr.movies.quality_profiles` | `HD Bluray + WEB` and `UHD Bluray + WEB`. |
| `sonarr.shows.quality_profiles` | `WEB-1080p`. |
| `radarr.movies.custom_format_groups.add` | The guide's Golden Rule and Unwanted Formats groups, which reject poor groups and re-encodes. `sonarr.shows.custom_format_groups.add` does the same. |
| `radarr.movies.base_url` | The app on localhost. `sonarr.shows.base_url` does the same. |
| `radarr.movies.api_key._secret` | The key file from [arr-keys](arr-keys.md). `sonarr.shows.api_key._secret` does the same. |
| `recyclarr.requires` | `arr-keys.service`, ordered by `recyclarr.after`. |
| `recyclarr.serviceConfig.StateDirectoryMode` | `0700`, with `serviceConfig.UMask` `0077`, because the rendered config holds the API keys. |

A score that the guide does not have resets to 0.

## What the module does not set

- **The profile of an existing title.** It stays until you change it in the app.
- **Size limits.** They would apply to every profile in the app, not only these.
- **The default profile for requests.** Choose it in Seerr.

## What depends on it

Nothing. The profiles reject YTS releases, which the guide lists as low quality, and they replace a file when a better release appears.

## Common tasks

- Sync now: `sudo systemctl start recyclarr`, then read `journalctl -u recyclarr`.
- Use a profile: change it on a few titles first. Moving the whole library can start many large downloads.
- Add a profile: find its `trash_id` with `recyclarr config list templates`, and add it to the module.
