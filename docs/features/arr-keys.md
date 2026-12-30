# Arr keys

Sonarr and Radarr make their own API keys and keep them in `config.xml`. This feature copies them to files that only root can read, so that other units can use them. The `arr-keys` feature lives in `modules/services/arr-keys.nix`. [Bazarr](bazarr.md), [Recyclarr](recyclarr.md) and [stalled-downloads](stalled-downloads.md) import it, and the `nas` host gets it through them.

## Why the nas host uses it

- **No key is in the repo.** The apps create the keys. Reading them from `config.xml` keeps them out of git and the Nix store.
- **A changed key needs no second copy.** The files are written again every time that a unit that needs them starts. A key that came with a migrated config, or one that was changed in the app, works.
- **One reader.** Every unit that needs a key reads the same files.

## What the module sets

| Setting | Effect |
|---|---|
| `systemd.services.arr-keys.serviceConfig.ExecStart` | Reads the `ApiKey` from `config.xml` in each app's data directory, and writes `/run/arr-keys/sonarr` and `/run/arr-keys/radarr`. It waits up to two minutes for a key, because an app writes `config.xml` a few seconds after its first start, and fails when a file still has none. The unit has `arr-keys.description` and `arr-keys.after`, which orders it after both apps, and `serviceConfig.Type` is `oneshot`. |
| `systemd.services.arr-keys.serviceConfig.RuntimeDirectory` | `arr-keys`, which is `/run/arr-keys`, with `serviceConfig.RuntimeDirectoryMode` `0700`, so that only root can read it. `serviceConfig.RuntimeDirectoryPreserve` keeps the files after the oneshot ends. |

A unit that needs the keys sets `requires` and `after` to `arr-keys.service`, so that the keys are fresh when it starts. A unit that runs as another user passes the files in with `LoadCredential`.

## What the module does not set

- **No copy for ordinary users.** The directory is `0700` and owned by root.
- **No key for Prowlarr or Seerr.** Only the two apps that the other features use.

## What depends on arr keys

- **[Bazarr](bazarr.md)** loads them as credentials.
- **[Recyclarr](recyclarr.md)** reads `/run/arr-keys/sonarr` and `/run/arr-keys/radarr` for its config.
- **[Stalled downloads](stalled-downloads.md)** loads them as credentials.
- **The apps' data directories.** The module reads `services.sonarr.dataDir` and `services.radarr.dataDir`. On a fresh host, the apps must have started once, so that `config.xml` has a key.

## Common tasks

- To read a key, run `sudo cat /run/arr-keys/sonarr`. The files exist after the first start of a unit that needs them.
- To write them again, run `sudo systemctl start arr-keys`.
