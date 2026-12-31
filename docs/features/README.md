# Features

One page per feature module. The page name matches `flake.modules.nixos.<name>`.

| Page | What it does | Hosts |
|---|---|---|
| [ssh.md](ssh.md) | Key-only OpenSSH | All |
| [tailscale.md](tailscale.md) | Joins the tailnet | All |
| [media-stack.md](media-stack.md) | Jellyfin and the apps that feed it | `nas` |
| [mullvad-exit-node.md](mullvad-exit-node.md) | Mullvad exit node with a kill switch | `nas` |
| [bazarr.md](bazarr.md) | Subtitles | `nas` |
| [recyclarr.md](recyclarr.md) | Quality profiles from the TRaSH guides | `nas` |
| [stalled-downloads.md](stalled-downloads.md) | Replaces torrents that make no progress | `nas` |
| [samba.md](samba.md) | SMB shares of `/data/files` and the library | `nas` |
| [arr-keys.md](arr-keys.md) | Shares the Sonarr and Radarr API keys with other units | `nas` |
