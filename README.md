# nixserver

The NixOS configuration for the servers in my homelab. One flake defines every server, and [deploy-rs](https://github.com/serokell/deploy-rs) deploys them from my laptop.

The laptop's configuration is in [noahhhx/nixos](https://github.com/noahhhx/nixos). The two repos are separate so that a desktop update never changes a server, and the reverse.

## What every server gets

A host imports the `server` bundle from `modules/core/server.nix`. The bundle gives every server the following setup:

- Flakes enabled, weekly garbage collection, and the firewall on.
- The user `noah` in `wheel`, with SSH key login only and passwordless sudo.
- Root SSH login by key only, which deploy-rs uses.
- Tailscale, with `tailscale0` trusted by the firewall.
- sops-nix, which decrypts secrets with the host's SSH host key.
- disko, so the host declares its disk layout in Nix.

No host exists yet.

## Use it

Enter the dev shell for `deploy`, `nixos-anywhere`, `sops`, and `ssh-to-age`:

```sh
nix develop
```

With direnv, the shell loads when you `cd` into the repo.

- To install a new machine, follow [docs/add-a-host.md](docs/add-a-host.md).
- To push a change to running hosts, follow [docs/deploy.md](docs/deploy.md).
- To check a change before you deploy it, run `./scripts/verify.sh`. [AGENTS.md](AGENTS.md) lists the tiers.

[docs/design.md](docs/design.md) explains why the repo is built this way.

## Layout

```
flake.nix                  inputs and the mkFlake call, nothing else
modules/
  systems.nix              target platforms
  hosts.nix                the hosts option, which builds nixosConfigurations
  deploy.nix               deploy-rs nodes and checks, one node per host
  verification.nix         formatter, checks, dev shell
  core/                    the server bundle: base, users, secrets, disko
  networking/              ssh, tailscale
  hosts/                   one file per machine
.sops.yaml                 who can decrypt each file under secrets/
scripts/verify.sh          the fmt, eval, build, and vm tiers
```
