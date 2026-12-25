# Features

Each page documents one feature module: why the servers use it, what the module sets, and what depends on it. The page name matches the module name, `flake.modules.nixos.<name>`. Related features can share a group directory, such as `hermes/`.

| Page | Module | Hosts |
|---|---|---|
| [egress-lockdown.md](egress-lockdown.md) | `modules/networking/egress-lockdown.nix` | Hosts that must not reach the LAN |
| [hermes/hermes-backup.md](hermes/hermes-backup.md) | `modules/services/hermes/hermes-backup.nix` | Hosts that run Hermes |
| [hermes/hermes-brain.md](hermes/hermes-brain.md) | `modules/services/hermes/hermes-brain.nix` | Hosts that run Hermes |
| [hermes/hermes.md](hermes/hermes.md) | `modules/services/hermes/hermes.nix` | Hosts that run Hermes |
| [ssh.md](ssh.md) | `modules/networking/ssh.nix` | Every host, through the `server` bundle |
| [tailscale.md](tailscale.md) | `modules/networking/tailscale.nix` | Every host, through the `server` bundle |
