# Recyclarr

Recyclarr copies quality profiles and custom formats from the [TRaSH guides](https://trash-guides.info) into Sonarr and Radarr every day. The `recyclarr` feature lives in `modules/services/recyclarr.nix`. The `nas` host uses it with the [media-stack feature](media-stack.md).

## Why the nas host uses it

- **The rules are in git.** Without it, quality rules live only in the apps' databases.
- **The guide changes.** New poor-quality release groups appear all the time. A daily sync picks them up.

## What the module sets

| Setting | Effect |
|---|---|
| `services.recyclarr.enable` | Runs `recyclarr sync` once a day, from a timer. |
| `services.recyclarr.configuration.radarr.movies.quality_profiles` | The profiles `HD Bluray + WEB` and `UHD Bluray + WEB`. A `trash_id` names each one. `reset_unmatched_scores` sets a score that the guide does not have back to 0. |
| `services.recyclarr.configuration.radarr.movies.custom_format_groups.add` | The guide's Golden Rule and Unwanted Formats groups. They reject low-quality groups and re-encodes. |
| `services.recyclarr.configuration.sonarr.shows.quality_profiles` | The profile `WEB-1080p`. |
| `services.recyclarr.configuration.sonarr.shows.custom_format_groups.add` | The same two groups, for Sonarr. |
| `services.recyclarr.configuration.radarr.movies.base_url` | The app's port on localhost. `sonarr.shows.base_url` is the same for Sonarr. |
| `services.recyclarr.configuration.radarr.movies.api_key._secret` | A file under `/run/recyclarr-keys`. `sonarr.shows.api_key._secret` is the same for Sonarr. |
| `systemd.services.recyclarr-keys.serviceConfig.ExecStart` | Reads each app's API key from its `config.xml` before every sync, so no key is in the repo. The unit has `recyclarr-keys.description`, `recyclarr-keys.after`, and `serviceConfig.Type`. |
| `systemd.services.recyclarr-keys.serviceConfig.RuntimeDirectory` | `/run/recyclarr-keys`, which only root can read (`serviceConfig.RuntimeDirectoryMode`). `serviceConfig.RuntimeDirectoryPreserve` keeps it for the sync. |
| `systemd.services.recyclarr.requires` | `recyclarr-keys.service`, and `recyclarr.after` orders the sync after it. |
| `systemd.services.recyclarr.serviceConfig.StateDirectoryMode` | `0700`, and `recyclarr.serviceConfig.UMask` is `0077`. The rendered config holds the API keys, and the nixpkgs module leaves it readable by every user. |

## What the module does not set

- **No change to a movie or a series that you already have.** Recyclarr adds profiles. A title keeps its profile until you change it.
- **No size limits.** Recyclarr's `quality_definition` sets them for every profile in the app, not only for its own.
- **No default profile for requests.** Choose it in Seerr.

## What depends on Recyclarr

- **YTS releases.** The guide lists YTS as low quality, so the new Radarr profiles reject its releases. The apps' own profiles still take them.
- **Upgrades.** The new profiles replace a file when a better release appears. Moving the whole library to one of them can start many large downloads.
- **The internet.** Each sync fetches the guide from GitHub. `vm-test-nas` has no internet, so it checks the API keys and the config, not a sync. The configuration was synced by hand against Radarr 7.0.3 and Sonarr 5.0.0.

## Common tasks

- To sync now, run `sudo systemctl start recyclarr`, and read `journalctl -u recyclarr`.
- To use a new profile, select titles in the app and change their profile. Start with a few.
- To find another profile, run `recyclarr config list templates`, and copy its `trash_id` into the module. The profiles of one app go in the same instance.
