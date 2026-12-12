# Features

Each page documents one feature module: why the servers use it, what the module sets, and what depends on it. The page name matches the module name, `flake.modules.nixos.<name>`.

| Page | Module | Hosts |
|---|---|---|
| [egress-lockdown.md](egress-lockdown.md) | `modules/networking/egress-lockdown.nix` | Hosts that must not reach the LAN |
| [hermes-backup.md](hermes-backup.md) | `modules/services/hermes-backup.nix` | Hosts that run Hermes |
| [hermes-brain.md](hermes-brain.md) | `modules/services/hermes-brain.nix` | Hosts that run Hermes |
| [hermes.md](hermes.md) | `modules/services/hermes.nix` | Hosts that run Hermes |
| [ssh.md](ssh.md) | `modules/networking/ssh.nix` | Every host, through the `server` bundle |
| [tailscale.md](tailscale.md) | `modules/networking/tailscale.nix` | Every host, through the `server` bundle |
