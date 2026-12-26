"""Remove torrents that make no progress from Sonarr and Radarr.

Each run asks every app for its queue and judges the torrents in it. A torrent
that has made no real progress since the last run gets a strike. At --strikes
strikes, the app removes it from the download client, blocklists the release,
and searches again by itself.

Only the standard library is used. The API keys are read from files, never from
the command line.

    stalled-downloads.py --state state.json --strikes 12 \
        --app sonarr http://localhost:8989 sonarr.key \
        --app radarr http://localhost:7878 radarr.key \
        --tunnel-url https://am.i.mullvad.net/json
"""

import argparse
import json
import os
import sys
import tempfile
import urllib.parse
import urllib.request

# A run with less progress than this share of the torrent's size is a strike.
# The cap keeps a very large torrent that downloads slowly.
PROGRESS = 0.01
PROGRESS_CAP = 256 * 2**20
PAGE_SIZE = 1000

# The query parameter that keeps items of an unknown series or movie out of
# the queue. Such an item belongs to no one, so this script leaves it alone.
UNKNOWN_ITEMS = {
    "sonarr": "includeUnknownSeriesItems",
    "radarr": "includeUnknownMovieItems",
}

# What the apps say when qBittorrent reports a fault of this host, such as a
# full disk. It hits every torrent at once, and no torrent is to blame.
HOST_FAULTS = {
    "qBittorrent is reporting an error",
    "qBittorrent is reporting missing files",
}

# The health checks that say the app cannot use its download client.
CLIENT_CHECKS = {"DownloadClientCheck", "DownloadClientStatusCheck"}


def call(base, key, method, path, query=()):
    url = base + path
    if query:
        url += "?" + urllib.parse.urlencode(query)
    request = urllib.request.Request(url, method=method, headers={"X-Api-Key": key})
    with urllib.request.urlopen(request, timeout=60) as response:
        body = response.read()
    return json.loads(body) if body.strip() else None


def tunnel_up(urls):
    """True when one of the URLs answers. This runs as a user that can reach
    the internet only through the tunnel, so an answer means the tunnel works."""
    for url in urls:
        try:
            with urllib.request.urlopen(url, timeout=20):
                return True
        except OSError:
            continue
    return False


def queue(name, base, key):
    records = []
    page = 1
    while True:
        body = call(
            base,
            key,
            "GET",
            "/api/v3/queue",
            [("page", page), ("pageSize", PAGE_SIZE), (UNKNOWN_ITEMS[name], "false")],
        )
        records += body["records"]
        if not body["records"] or len(records) >= body["totalRecords"]:
            return records
        page += 1


def client_problem(health, records):
    """Why the app cannot use its download client, or None."""
    for check in health:
        if check["source"] in CLIENT_CHECKS:
            return check.get("message") or check["source"]
    for record in records:
        if record.get("status") == "downloadClientUnavailable":
            return "a release waits for a download client"
    return None


def torrents(records):
    """The torrents of the queue by download id. A season pack has a record for
    each episode, and each one holds the size and sizeleft of the whole
    torrent, so one record stands for the pack."""
    found = {}
    for record in records:
        if record.get("protocol") == "torrent" and record.get("downloadId"):
            found.setdefault(record["downloadId"], []).append(record)
    return found


def numbers(group):
    size = max(int(r.get("size") or 0) for r in group)
    left = max(int(r.get("sizeleft") or 0) for r in group)
    return size, left


def verdict(record, size, left):
    """What this run means for the torrent. "judge" when it should be
    downloading, "hold" when it cannot download now through no fault of its
    own, and "reset" when it is paused, completed, or importing."""
    if record.get("trackedDownloadState") != "downloading":
        return "reset"
    # The app has no grab history for a torrent that was added by hand. It
    # could delete such a torrent, but not blocklist or replace it.
    if not record.get("added") or (size > 0 and left == 0):
        return "reset"
    status = record.get("status")
    message = record.get("errorMessage")
    if message in HOST_FAULTS:
        return "hold"
    # qBittorrent reports a torrent that is fetching metadata as queued, with a
    # message. One that waits for its turn is queued with no message.
    if status == "queued" and not message:
        return "hold"
    return "judge" if status in ("downloading", "warning", "queued") else "reset"


def judge(old, size, left, verdict):
    """The new entry for a torrent: its size, the sizeleft at the last real
    progress, and its strikes."""
    fresh = {"size": size, "sizeleft": left, "strikes": 0}
    if verdict == "reset" or old is None or old["size"] != size:
        return fresh
    if verdict == "hold":
        return old
    if old["sizeleft"] - left >= max(min(size * PROGRESS, PROGRESS_CAP), 1):
        return fresh
    return {
        "size": size,
        "sizeleft": max(old["sizeleft"], left),
        "strikes": old["strikes"] + 1,
    }


def process(name, base, key_path, old, limit):
    """Judge one app's torrents. Returns the app's new entries and whether all
    went well. Raises when the app cannot be asked."""
    with open(key_path) as f:
        key = f.read().strip()
    health = call(base, key, "GET", "/api/v3/health")
    records = queue(name, base, key)
    problem = client_problem(health, records)
    if problem:
        print(f"{name}: no change, the download client is unavailable ({problem})")
        return old, True

    entries = {}
    ok = True
    found = torrents(records)
    for download_id, group in found.items():
        size, left = numbers(group)
        entry = judge(old.get(download_id), size, left, verdict(group[0], size, left))
        if entry["strikes"] < limit:
            entries[download_id] = entry
            continue
        try:
            call(
                base,
                key,
                "DELETE",
                f"/api/v3/queue/{group[0]['id']}",
                [
                    ("removeFromClient", "true"),
                    ("blocklist", "true"),
                    ("skipRedownload", "false"),
                ],
            )
            print(f'{name}: removed "{group[0]["title"]}" after {entry["strikes"]} strikes')
        except OSError as error:
            print(f'{name}: cannot remove "{group[0]["title"]}": {error}', file=sys.stderr)
            entries[download_id] = entry
            ok = False
    striking = sum(1 for e in entries.values() if e["strikes"] > 0)
    print(f"{name}: {len(found)} torrents, {striking} without progress")
    return entries, ok


def load(path):
    """The saved entries. A missing or damaged file means a start from zero."""
    try:
        with open(path) as f:
            data = json.load(f)
        return {
            app: {
                download_id: {
                    "size": int(e["size"]),
                    "sizeleft": int(e["sizeleft"]),
                    "strikes": int(e["strikes"]),
                }
                for download_id, e in entries.items()
            }
            for app, entries in data.items()
        }
    except FileNotFoundError:
        return {}
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        print(f"cannot read {path}, starting from zero: {error}", file=sys.stderr)
        return {}


def save(path, state):
    """Writes the file whole or not at all."""
    directory = os.path.dirname(os.path.abspath(path))
    fd, temporary = tempfile.mkstemp(dir=directory, prefix=".state-")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(state, f, indent=1, sort_keys=True)
            f.flush()
            os.fsync(f.fileno())
        os.replace(temporary, path)
    except BaseException:
        os.unlink(temporary)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--state", required=True, help="the JSON file for strikes")
    parser.add_argument("--strikes", type=int, required=True, help="strikes that remove a torrent")
    parser.add_argument(
        "--app",
        nargs=3,
        action="append",
        required=True,
        metavar=("NAME", "URL", "KEYFILE"),
        help="sonarr or radarr, its base URL, and a file that holds its API key",
    )
    parser.add_argument(
        "--tunnel-url",
        action="append",
        default=[],
        help="a URL that answers only when the tunnel works. With none, there is no check",
    )
    args = parser.parse_args()
    for name, _, _ in args.app:
        if name not in UNKNOWN_ITEMS:
            parser.error(f"unknown app {name}, use sonarr or radarr")

    if args.tunnel_url and not tunnel_up(args.tunnel_url):
        print("no change, the tunnel does not work")
        return 0

    state = load(args.state)
    failed = False
    for name, base, key_path in args.app:
        try:
            state[name], ok = process(name, base, key_path, state.get(name, {}), args.strikes)
            failed = failed or not ok
        except (OSError, ValueError, KeyError) as error:
            print(f"{name}: no change, cannot ask the app: {error}", file=sys.stderr)
            failed = True
    save(args.state, state)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
