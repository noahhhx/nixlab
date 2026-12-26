# Stalled downloads

A torrent that makes no progress stays in the queue for ever. This feature finds it, and Sonarr or Radarr removes it, blocklists the release, and searches again by itself. The `stalled-downloads` feature lives in `modules/services/stalled-downloads.nix`, and the script is `modules/services/stalled-downloads.py`. The `nas` host uses it with the [media-stack feature](media-stack.md).

## Why the nas host uses it

- **Nobody has to look at the queue.** Dead releases and magnet links with no peers sit there until someone removes them by hand. Here they go after about 6 hours, and the app picks another release.
- **The apps already know how to replace a release.** The script does only what the queue's remove button does with "Add to blocklist" ticked. The blocklist keeps the same release from coming back, and the app's own failed download handling searches again.
- **qBittorrent needs no password for this.** The script talks only to Sonarr and Radarr, with their API keys. The apps tell it what qBittorrent reports.

## What the module sets

| Setting | Effect |
|---|---|
| `systemd.services.stalled-downloads.serviceConfig.ExecStart` | Runs the script with the state file, the strike limit (12), both apps with their URLs and key files, and the two tunnel checks. The next section describes the script. The unit has `stalled-downloads.description`, and `serviceConfig.Type` is `oneshot`. |
| `systemd.services.stalled-downloads.serviceConfig.User` | `stalled-downloads`, a system user with the static id 1401 (`users.users.stalled-downloads.uid`, with `stalled-downloads.isSystemUser` and `stalled-downloads.group` set, and `users.groups.stalled-downloads` for the group). |
| `nixlab.mullvadExitNode.tunnelOnlyUsers` | `stalled-downloads`. The [kill switch](mullvad-exit-node.md) rejects its traffic over any interface except loopback and `tailscale0`. The script reaches Sonarr and Radarr over loopback. |
| `systemd.services.stalled-downloads.requires` | `arr-keys.service` and `nftables.service`, and `stalled-downloads.after` orders the run after both, and after `sonarr.service`, `radarr.service`, and `tailscaled.service`. Without the kill switch, a dead tunnel could look alive over the home connection, so the unit does not run without `nftables.service`. |
| `systemd.services.stalled-downloads.serviceConfig.LoadCredential` | The two key files that [arr-keys](arr-keys.md) writes. systemd reads them as root and puts a copy in a directory that only `stalled-downloads` can read (`%d`). The keys are not in the repo, in the Nix store, or in the command line. |
| `systemd.services.stalled-downloads.serviceConfig.StateDirectory` | `stalled-downloads`, which is `/var/lib/stalled-downloads`, with `serviceConfig.StateDirectoryMode` `0700`. The file `state.json` holds the strikes. |
| `systemd.services.stalled-downloads.environment.SSL_CERT_FILE` | The system's CA bundle, so that the script can check the tunnel servers' certificates. |
| `systemd.timers.stalled-downloads.timerConfig.OnUnitActiveSec` | 30 minutes, and `timerConfig.OnBootSec` is 10 minutes, so that the apps and the tunnel are up first. `timers.stalled-downloads.wantedBy` is `timers.target`. |

The strike limit and the interval are plain values at the top of the module. To change them, edit `strikes` and `interval` there. Twelve strikes at 30 minutes are 6 hours.

### What the script does

Each run does these steps:

1. **It checks the tunnel.** It asks `https://am.i.mullvad.net/json` and then `https://www.cloudflare.com/cdn-cgi/trace`, the two servers that the [mullvad-exit-node feature](mullvad-exit-node.md) asks. The user is covered by the kill switch, so an answer can only have come through the tunnel. If neither answers, the tunnel is down, every torrent is stalled, and none of that is the torrents' fault. The run ends with exit 0 and changes nothing: no strike, no removal, and not even a request to the apps.
2. **It asks each app, one after the other.** An app that does not answer, or answers with an error, is logged and skipped, and the run exits 1 at the end. Its strikes stay as they were. The other app is not affected.
3. **It skips an app whose download client is unavailable.** That is a health check `DownloadClientCheck` or `DownloadClientStatusCheck` in `/api/v3/health`, or a queue item with the status `downloadClientUnavailable`. Nothing changes for that app, and its strikes stay.
4. **It reads the queue** from `/api/v3/queue`, page by page, with `includeUnknownSeriesItems=false` (`includeUnknownMovieItems=false` for Radarr), and keeps the torrents. A season pack has one record for each episode, all with the same `downloadId` and the size and `sizeleft` of the whole torrent, so records are grouped by `downloadId`, and a pack counts once.
5. **It judges each torrent.** A torrent gets a strike when it should be downloading and its `sizeleft` has fallen by less than 1% of its size, or 256 MiB if that is less, since the last real progress. Real progress sets the strikes to 0. The first run that sees a torrent only records it.
   - **It should be downloading** when `trackedDownloadState` is `downloading` and the `status` is `downloading` or `warning` (qBittorrent's `stalledDL`), or `queued` with an `errorMessage` (`metaDL` and `forcedMetaDL`, a magnet link that has no metadata).
   - **It gets no strike, and keeps the ones it has,** when it is `queued` with no message (`queuedDL`), or when qBittorrent reports an error or missing files. A full disk puts every torrent in that state at once, and removing them would blocklist good releases. The script knows these two by the app's English message, so keep Sonarr and Radarr in English.
   - **It gets no strike, and its record starts over,** when it was added by hand and not by the app, `paused` (`stoppedDL`), `completed`, or in any other state, such as `importPending`, `importing`, or `importBlocked`, or when all of it is downloaded.
6. **It removes at 12 strikes** with `DELETE /api/v3/queue/{id}?removeFromClient=true&blocklist=true&skipRedownload=false`, once for each `downloadId`, and logs one line: the app, the title, and the strikes. The app deletes the torrent and its data from qBittorrent, blocklists the release, and searches again.
7. **It saves the state**, in one atomic write. A torrent that is no longer in the queue is dropped. A missing or damaged file means that every torrent starts again at zero.

## What the module does not set

- **No check that qBittorrent itself has peers.** The tunnel check shows that the host gets out through the tunnel. If only qBittorrent loses its connection for 6 hours, its torrents count as stalled.
- **No setting in Sonarr or Radarr.** The search after a removal needs **Redownload** (`AutoRedownloadFailed`) to be on, in Settings, Download Clients, Failed Download Handling. It is on by default. With it off, the release is removed and blocklisted, and nothing replaces it.
- **No qBittorrent password.** The script never talks to qBittorrent.
- **No check of an item with no series or movie.** A torrent that the app cannot match belongs to nobody, so the script leaves it alone.
- **No usenet.** Only torrents are judged.
- **No alert.** A run that fails shows in `systemctl status stalled-downloads`, and nothing sends a message.

## What depends on stalled downloads

- **The media stack.** The unit reads the apps' ports from `services.sonarr` and `services.radarr`, and needs them running. It also needs the [mullvad-exit-node feature](mullvad-exit-node.md), which supplies the kill switch.
- **DNS through the tunnel.** The user's name lookups must go through the tunnel too, as [the nas host page](../hosts/nas.md#first-run) says. A lookup that goes to the router is rejected, the tunnel check fails, and the run does nothing. That is the safe direction.
- **The queue API of version 3.** The script was written against Sonarr 5.0.0.2997 and Radarr 7.0.3.10918. Sonarr 5 has a newer API (`Sonarr.Api.V5`), and its version 3 queue is served by a class named `ObsoleteQueueService`. A later Sonarr may drop version 3.
- **The VM test.** `vm-test-nas` runs the real unit against stand-ins for Sonarr and Radarr, and checks what they receive.

## What each claim rests on

These come from the source of Sonarr v5.0.0.2997 and Radarr v7.0.3.10918, not from a run against a real qBittorrent.

- **One record for each episode, with the size of the whole torrent.** `ObsoleteQueueService.MapQueue` in `src/NzbDrone.Core/Queue/ObsoleteQueueService.cs` makes one record for each episode of the tracked download. Each one gets `Size = DownloadItem.TotalSize` and `SizeLeft = DownloadItem.RemainingSize`, and the same `DownloadId`. Radarr's `QueueService` makes one record for each download.
- **What qBittorrent's states become.** `GetItems` in `src/NzbDrone.Core/Download/Clients/QBittorrent/QBittorrent.cs`: `stalledDL`, `missingFiles`, and `error` are `Warning`, with a message. `metaDL` and `forcedMetaDL` are `Queued` with the message "qBittorrent is downloading metadata", or `Warning` when DHT is off. `queuedDL`, `checkingDL`, and `checkingResumeData` are `Queued` with no message. `stoppedDL` and `pausedDL` are `Paused`. The `UP` states are `Completed`. `forcedDL`, `downloading`, and `moving` are `Downloading`. A `Warning` or `Queued` item never becomes failed on its own: the app's failed download handling acts on the status `Failed` only, which qBittorrent never gives.
- **`trackedDownloadState`.** `TrackedDownloadState` in `TrackedDownload.cs` has `Downloading`, `ImportBlocked`, `ImportPending`, `Importing`, `Imported`, `FailedPending`, `Failed`, and `Ignored`. A download that is still in the client starts in `Downloading`, and `CompletedDownloadService` moves it on. The API writes them in camel case (`STJson.cs`).
- **An unreachable client.** In `DownloadMonitoringService.ProcessClientDownloads`, a client that throws gives no items. `UpdateTrackable` then marks that client's tracked downloads as not trackable, and the queue is rebuilt without them. So the items do not stay in the queue with a status. The script then does not see them, and a torrent that is not in the queue loses its strikes. The health checks `DownloadClientCheck` and `DownloadClientStatusCheck` (`src/NzbDrone.Core/HealthCheck/Checks`) and the queue status `DownloadClientUnavailable`, which comes from pending releases, are what the script can see.
- **The removal.** `QueueController.RemoveAction` in `Sonarr.Api.V3/Queue/QueueController.cs` (`Radarr.Api.V3` for Radarr) calls `RemoveItem(item, true)` on the client when `removeFromClient` is true, which deletes the torrent and its data. With `blocklist` it calls `FailedDownloadService.MarkAsFailed(trackedDownload, …, skipRedownload)`, which publishes `DownloadFailedEvent`. `BlocklistService` handles it and adds the release to the blocklist. `RedownloadFailedDownloadService` handles it last, and returns at once when `skipRedownload` is set or `AutoRedownloadFailed` is off.
- **The search after a pack.** For a pack, the event holds every episode of the pack. In Sonarr, `RedownloadFailedDownloadService` pushes a `SeasonSearchCommand` for each season that the pack covers whole, and an `EpisodeSearchCommand` for the rest. A single episode gets an `EpisodeSearchCommand`. In Radarr, a `MoviesSearchCommand`. Any record's id removes the whole download: `GetTrackedDownload` finds the tracked download by `downloadId`.
- **Paging.** The queue's default page size is 10 (`PagingResource.cs`), so the script asks for 1000 and reads on until it has `totalRecords` records.

## Common tasks

- To run it now, run `sudo systemctl start stalled-downloads`, and read `journalctl -u stalled-downloads`. Every run counts, so a torrent without progress gets a strike from this one too.
- To see the strikes, run `sudo cat /var/lib/stalled-downloads/state.json`. Each torrent has its size, its `sizeleft` at the last progress, and its strikes.
- To start every torrent again from zero, delete that file.
- To run the script by hand against another Sonarr, with no tunnel check and a state file of your own:

  ```sh
  echo -n "$SONARR_API_KEY" > /tmp/sonarr.key
  python3 -I modules/services/stalled-downloads.py --state /tmp/state.json --strikes 12 \
  	--app sonarr http://sonarr.example:8989 /tmp/sonarr.key
  ```

  Each run adds a strike to a torrent without progress. Use `--strikes 2` to see a removal in two runs, and read what the script logs. It removes for real.
