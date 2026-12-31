# Design

## One flake

Every server lives in one flake with one `flake.lock`. A host can read another host's configuration, so each value is written once. Every server runs the same nixpkgs, and `nix flake update` moves them all together.

The laptop has [its own repo](https://github.com/noahhhx/nixos), so a desktop update never changes a server.

## The Dendritic pattern

Every `.nix` file under `modules/` is a flake-parts module, and `import-tree` imports all of them. A file implements one feature as `flake.modules.nixos.<name>`, and a host is a list of features.

`modules/hosts.nix` holds the one list of machines. Each entry becomes a `nixosConfigurations.<name>`, a `deploy.nodes.<name>`, and a `toplevel-<name>` check.

`modules/lint.nix` and `scripts/lint.sh` enforce the structure. They also check that each feature has a page that names every option it sets.

## Deploy with deploy-rs

The laptop builds each system, copies it over SSH, and activates it. If the host is then unreachable, deploy-rs rolls it back, so a broken network config cannot lock me out of a headless machine.

The binary comes from nixpkgs, for the binary cache. The library comes from the deploy-rs flake.

## Install with nixos-anywhere and disko

nixos-anywhere installs NixOS over SSH onto any Linux machine, and partitions its disks from the host's disko declaration. It writes the machine's hardware facts to `modules/hosts/_facts/<name>.nix`, which holds nothing else.

## Secrets

sops-nix decrypts secrets with an age key derived from the host's SSH host key, so no extra key is copied to a host. `.sops.yaml` lists who can decrypt each file.

A public commit is permanent, so a scan blocks a leak before the push. It treats addresses and the tailnet domain like credentials, because they map the network. See [secrets.md](secrets.md).
