# nixlab

The NixOS configuration for my homelab servers. One flake defines every server, and [deploy-rs](https://github.com/serokell/deploy-rs) deploys them from my laptop.

## Hosts

| Host | Role | Runs |
|---|---|---|
| [nas](docs/hosts/nas.md) | Media server | Jellyfin, Seerr, Sonarr, Radarr, Bazarr, Prowlarr, FlareSolverr, qBittorrent, Samba |

## Every server gets

- Key-only SSH, and passwordless sudo for `noah`
- [Tailscale](docs/features/tailscale.md), and a firewall that trusts the tailnet
- Secrets from sops-nix, and disks declared with disko
- Flakes, and weekly garbage collection

## Use it

`nix develop` opens a shell with the tools. With direnv, it loads by itself.

| To | Do |
|---|---|
| Check a change | `./scripts/verify.sh` |
| [Deploy](docs/deploy.md) | `deploy .#<host>` |
| Install a machine | [Add a host](docs/add-a-host.md) |
| Store a credential | [Secrets](docs/secrets.md) |

[Features](docs/features/README.md) documents each module. [Design](docs/design.md) explains how the repo is built.

## Layout

```
modules/
  hosts/        one file per machine
  core/         the base of every server
  networking/   ssh, tailscale, mullvad-exit-node
  services/     the apps
  checks/       VM tests of the nas host
scripts/        verification, linting, and the secret scan
docs/           hosts, features, and guides
```

This repo is public. It holds no credential and no private network fact.
