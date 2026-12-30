# nixlab

The NixOS configuration for the servers in my homelab. One flake defines every server, and [deploy-rs](https://github.com/serokell/deploy-rs) deploys them from my laptop.

The laptop's configuration is in [noahhhx/nixos](https://github.com/noahhhx/nixos). The two repos are separate so that a desktop update never changes a server, and the reverse.

This repo is public. No credential or private network fact is in it. [docs/secrets.md](docs/secrets.md) explains where those values go and how the repo blocks a leak.

## What every server gets

`modules/hosts.nix` adds the `server` bundle from `modules/core/server.nix` to every host. The bundle gives every server the following setup:

- Flakes enabled, weekly garbage collection, and the firewall on.
- The user `noah` in `wheel`, with SSH key login only and passwordless sudo.
- Root SSH login by key only, which deploy-rs uses.
- Tailscale, with `tailscale0` trusted by the firewall.
- sops-nix, which decrypts secrets with the host's SSH host key.
- disko, so the host declares its disk layout in Nix.

One host exists: `nas`, the media server. [docs/hosts/nas.md](docs/hosts/nas.md) covers its disks, its install, and its first run.

## Use it

Enter the dev shell for `deploy`, `nixos-anywhere`, `sops`, and `ssh-to-age`:

```sh
nix develop
```

With direnv, the shell loads when you `cd` into the repo.

- To install a new machine, follow [docs/add-a-host.md](docs/add-a-host.md). For the `nas`, follow [docs/hosts/nas.md](docs/hosts/nas.md) too.
- To push a change to running hosts, follow [docs/deploy.md](docs/deploy.md).
- To add a password, token, or other credential, follow [docs/secrets.md](docs/secrets.md).
- To check a change before you deploy it, run `./scripts/verify.sh`. The header of [scripts/verify.sh](scripts/verify.sh) lists the tiers.

[docs/design.md](docs/design.md) explains why the repo is built this way. [docs/features/](docs/features/README.md) has a page for each feature, such as [Tailscale](docs/features/tailscale.md), [Mullvad exit node](docs/features/mullvad-exit-node.md), and [Media stack](docs/features/media-stack.md).

## Layout

```
flake.nix                  inputs and the mkFlake call, nothing else
modules/
  systems.nix              target platforms
  hosts.nix                the hosts option, which builds nixosConfigurations
  deploy.nix               deploy-rs nodes and checks, one node per host
  verification.nix         formatter, checks, dev shell, vm-test-server
  checks/                  vm-test-nas, which installs and boots the nas host
  lint.nix                 repo rules that nix checks
  core/                    the server bundle: base, users, secrets, disko
  networking/              ssh, tailscale, mullvad-exit-node
  services/                media-stack, bazarr, recyclarr, arr-keys, stalled-downloads
  hosts/                   one file per machine
.sops.yaml                 who can decrypt each file under secrets/
.gitleaks.toml             what the secret scan flags
.githooks/pre-commit       runs the secret scan on each commit
.github/workflows/         runs scripts/verify.sh all on each push
scripts/verify.sh          the verification tiers
scripts/check-secrets.sh   the secret scan
scripts/lint.sh            repo rules that a text search checks
scripts/test-checks.sh     proves that each check fires
```
