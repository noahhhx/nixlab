# Design

This page explains how the repo is built and why. For steps, see [add-a-host.md](add-a-host.md) and [deploy.md](deploy.md).

## One flake for every server

Every server lives in this one flake, because servers depend on each other. A NAS exports shares that other servers mount. A reverse proxy needs the address and port of every service. In one flake, a host can read another host's configuration, so each value is written once. With a repo per machine, the values are copied by hand and drift apart.

One `flake.lock` also means every server runs the same nixpkgs. `nix flake update` moves every server at once, and `./scripts/verify.sh all` tests every server at once.

The laptop has its own repo, so it updates on its own schedule. Desktop inputs such as Hyprland change often. A server changes only when a server change is made.

## The Dendritic pattern

The repo uses the same pattern as `noahhhx/nixos`, so both repos follow the same rules. Every `.nix` file under `modules/` is a flake-parts module, and `import-tree` imports all of them. A file implements one feature and contributes it as `flake.modules.nixos.<name>`. A host is a list of those features.

The `hosts` option in `modules/hosts.nix` is the one list of machines. Each entry produces a `nixosConfigurations.<name>`, a `deploy.nodes.<name>`, and a `toplevel-<name>` check. A host never appears in two places.

## Deploy with deploy-rs

deploy-rs builds each host's system on the laptop, copies it over SSH, and activates it. If the host cannot reach the laptop again after activation, deploy-rs rolls it back. The rollback is the main reason to use deploy-rs over `nixos-rebuild --target-host`. A broken network or SSH config cannot lock me out of a headless machine.

deploy-rs connects as `root` to the host name, and Tailscale MagicDNS resolves that name. A host can override the address with `hosts.<name>.deploy.hostname`.

The `deploy-rs` binary comes from nixpkgs, so it downloads from the binary cache. The library functions come from the deploy-rs flake.

## Install with nixos-anywhere and disko

nixos-anywhere installs NixOS over SSH onto any Linux machine, including a machine booted from the NixOS installer ISO. It partitions the disks from the host's disko declaration, so the disk layout lives in the repo instead of in a manual step. Reinstalling a machine is one command.

Hardware facts, such as the kernel modules for the disk controller, come from the machine itself. nixos-anywhere writes them at install time to `modules/hosts/_facts/<name>.nix`. `modules/lint.nix` rejects a facts file that holds anything else, and a host file that sets hardware facts itself.

## Secrets

sops-nix decrypts secrets on each host with an age key that it derives from the host's SSH host key, so no extra key has to be copied to a host. I edit secrets on my laptop with my own SSH key. `.sops.yaml` lists who can decrypt each file.

No secret exists yet, so `secrets/` does not exist yet.

## A public repo

The repo is public, so every commit is public and permanent. A secret removed in a later commit is still in the history, and forks keep it even after a history rewrite.

A cleanup after a push comes too late, so a scan stops the value before it reaches GitHub. The scan treats private network facts, such as addresses and the tailnet domain, the same as credentials. An address is not a password, but it maps the network for an attacker. A server config never needs the literal value while MagicDNS names work. [secrets.md](secrets.md) has the rules and the steps.
