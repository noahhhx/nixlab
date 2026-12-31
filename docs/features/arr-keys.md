# Arr keys

Copies the API keys of Sonarr and Radarr to files that only root can read, for other units to use. The module is `modules/services/arr-keys.nix`.

## Why

The apps create their own keys. Reading them from each app's `config.xml` keeps them out of git and the Nix store, and a changed key needs no second copy.

## What the module sets

| Setting | Effect |
|---|---|
| `arr-keys.serviceConfig.ExecStart` | Writes `/run/arr-keys/sonarr` and `/run/arr-keys/radarr`. Waits up to two minutes for a key, then fails. |
| `arr-keys.after` | Runs after both apps. |
| `serviceConfig.RuntimeDirectory` | `/run/arr-keys`, with `serviceConfig.RuntimeDirectoryMode` `0700`. `serviceConfig.RuntimeDirectoryPreserve` keeps it after the run. |
| `serviceConfig.Type` | `oneshot`, with an `arr-keys.description`. |

A unit that needs the keys sets `requires` and `after` to `arr-keys.service`, so they are fresh at each start. A unit that does not run as root loads them with `LoadCredential`.

## What the module does not set

- **Keys for Prowlarr or Seerr.** No other feature uses them.

## What depends on it

[Bazarr](bazarr.md), [Recyclarr](recyclarr.md), and [stalled-downloads](stalled-downloads.md) import this feature.

## Common tasks

- Read a key: `sudo cat /run/arr-keys/sonarr`
- Refresh both: `sudo systemctl start arr-keys`
