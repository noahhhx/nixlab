# Stalled downloads

Replaces torrents that make no progress for about 6 hours. Sonarr or Radarr removes the torrent, blocklists the release, and searches again. The module is `modules/services/stalled-downloads.nix`, and the script is `modules/services/stalled-downloads.py`.

## Why

Dead releases otherwise sit in the queue until someone removes them by hand. The script only presses the queue's own remove button, so the apps do the rest, and it needs no qBittorrent password.

## What the module sets

| Setting | Effect |
|---|---|
| `stalled-downloads.serviceConfig.ExecStart` | Runs the script with the strike limit, 12, and both apps. `serviceConfig.Type` is `oneshot`, with `stalled-downloads.description`. |
| `timerConfig.OnUnitActiveSec` | Every 30 minutes, from 10 minutes after boot (`timerConfig.OnBootSec`). `stalled-downloads.wantedBy` is `timers.target`. |
| `stalled-downloads.serviceConfig.User` | `stalled-downloads`, with a fixed `stalled-downloads.uid` of 1401, `stalled-downloads.isSystemUser`, `stalled-downloads.group`, and `users.groups.stalled-downloads`. |
| `mullvadExitNode.tunnelOnlyUsers` | `stalled-downloads`, so its tunnel check cannot pass over the home connection. |
| `stalled-downloads.requires` | `arr-keys.service` and `nftables.service`, ordered by `stalled-downloads.after`. |
| `serviceConfig.LoadCredential` | The key files from [arr-keys](arr-keys.md). |
| `serviceConfig.StateDirectory` | `/var/lib/stalled-downloads`, with `serviceConfig.StateDirectoryMode` `0700`. Holds the strikes. |
| `environment.SSL_CERT_FILE` | The CA bundle for the tunnel check. |

`strikes` and `interval` are at the top of the module.

### How a run works

1. **Check the tunnel.** If it is down, no torrent is to blame, and the run changes nothing.
2. **Read each app's queue.** An app that does not answer, or whose download client is unavailable, is skipped and keeps its strikes. A season pack counts as one torrent.
3. **Judge each torrent.** One that should be downloading gets a strike when it gained less than 1% of its size, or 256 MiB if that is less, since its last progress.
4. **Remove at 12 strikes.** The app deletes the torrent and its data, blocklists the release, and searches again.

| Torrent | Strikes |
|---|---|
| Downloading, stalled, or fetching metadata | One more, or back to 0 on progress |
| Waiting in the queue, or qBittorrent reports an error or missing files | Unchanged |
| Paused, completed, importing, or added by hand | Back to 0 |

## What the module does not set

- **The search after a removal.** It needs **Redownload** on, under Settings, Download Clients, Failed Download Handling in each app. It is on by default.
- **The apps' language.** Keep Sonarr and Radarr in English, because the script recognises qBittorrent's errors by their message.
- **A check of qBittorrent's own connection.** If it runs but reaches no peers for 6 hours, its torrents count as stalled.
- **Usenet, or items that match no series or movie.** The script ignores them.

## What depends on it

Nothing. The feature needs the [media-stack](media-stack.md) apps, their version 3 API, and DNS that [goes through the tunnel](../hosts/nas.md#check-the-tunnel).

## Common tasks

- **Run it now.** `sudo systemctl start stalled-downloads`, then read `journalctl -u stalled-downloads`. This run counts too.
- **See the strikes.** `sudo cat /var/lib/stalled-downloads/state.json`. Delete the file to start from zero.
- **Run it by hand against another Sonarr.** This removes torrents for real:

  ```sh
  echo -n "$SONARR_API_KEY" > /tmp/sonarr.key
  python3 -I modules/services/stalled-downloads.py --state /tmp/state.json --strikes 12 \
  	--app sonarr http://sonarr.example:8989 /tmp/sonarr.key
  ```
