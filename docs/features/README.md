# Features

Each page documents one feature module: why the servers use it, what the module sets, and what depends on it. The page name matches the module name, `flake.modules.nixos.<name>`.

| Page | Module | Hosts |
|---|---|---|
| [ssh.md](ssh.md) | `modules/networking/ssh.nix` | Every host, through the `server` bundle |
| [tailscale.md](tailscale.md) | `modules/networking/tailscale.nix` | Every host, through the `server` bundle |
| [mullvad-exit-node.md](mullvad-exit-node.md) | `modules/networking/mullvad-exit-node.nix` | `nas`, through the `media-stack` feature |
| [media-stack.md](media-stack.md) | `modules/services/media-stack.nix` | `nas` |
| [bazarr.md](bazarr.md) | `modules/services/bazarr.nix` | `nas` |
| [recyclarr.md](recyclarr.md) | `modules/services/recyclarr.nix` | `nas` |
| [arr-keys.md](arr-keys.md) | `modules/services/arr-keys.nix` | `nas`, through the `bazarr`, `recyclarr` and `stalled-downloads` features |
| [stalled-downloads.md](stalled-downloads.md) | `modules/services/stalled-downloads.nix` | `nas` |
