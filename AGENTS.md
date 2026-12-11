# AGENTS.md

This repo is the NixOS configuration for my homelab servers. Start with `README.md`. `docs/design.md` explains the structure.

## Rules

- **Build only what the task names.** Don't add hosts, services, a reverse proxy, monitoring, or shared service plumbing ahead of time. The migration plan is in `~/dev/homelab/docs/nix-migration.md`.
- **This repo is public.** Never commit a credential or a private network fact: a public or LAN IP, a Tailscale address, the tailnet domain, or an email address. Credentials and any private fact that a service needs go in `secrets/*.yaml`, encrypted with `sops`. Refer to hosts by MagicDNS name. `docs/secrets.md` has the steps.
- **Never weaken the secret scan to make it pass.** If `scripts/check-secrets.sh` flags a line, move the value to sops or use a reserved example value. Add `gitleaks:allow` or change `.gitleaks.toml` only with the user's go-ahead.
- **Never commit with `--no-verify`.** The pre-commit hook is the secret scan.
- **Never invent hardware facts.** `modules/hosts/_facts/<host>.nix` comes from nixos-anywhere at install time. Before the install, the file holds only `{ }`.
- **Deploying changes a live host.** Get the user's go-ahead before you run `deploy` or `nixos-anywhere`. Building and verifying need no go-ahead.
- **Document every feature.** A service or network feature has a page in `docs/features/`. See [Feature docs](#feature-docs).
- **Keep the homelab docs current.** When a service or host moves here, update `~/dev/homelab` in the same change, including the phase table in `docs/nix-migration.md`.

## Structure

The repo uses the [Dendritic pattern](https://github.com/vic/dendritic), the same as `~/nixos`:

1. Every `.nix` file except `flake.nix` is a flake-parts module. `import-tree` imports every file under `modules/` and skips paths that contain `/_`.
2. A feature lives in one file and contributes `flake.modules.nixos.<name>`. Name the file after the feature, not after a host.
3. Never import a sibling module by path. Reference it as `config.flake.modules.nixos.<name>`. The one exception is a host file, which imports its own `./_facts/<host>.nix`.
4. Don't use `specialArgs`. Share a value with a `let` binding or a flake-parts option.
5. A host is one file, `modules/hosts/<host>.nix`, that sets `hosts.<host>.module`. That entry produces `nixosConfigurations.<host>`, `deploy.nodes.<host>`, and the `toplevel-<host>` check.
6. `modules/hosts.nix` adds the `server` bundle from `modules/core/server.nix` to every host. A change to the bundle reaches every host.

## Feature docs

`docs/features/<name>.md` documents the feature `flake.modules.nixos.<name>`. `docs/features/README.md` lists every page.

When you add a feature, such as a service or a network feature, add its page in the same change:

1. Copy the sections of `docs/features/tailscale.md`: why the servers use the feature, what the module sets, what the module does not set, what depends on the feature, and common tasks.
2. In "What the module sets", list every option the module sets and its effect. Name each option and port exactly as the module does.
3. Link to the existing how-to pages, such as `docs/add-a-host.md`, instead of repeating their steps.
4. Add a row to the table in `docs/features/README.md`.

When you change a feature module, update its page in the same change. Check every option, port, and path on the page against the module. When you remove a feature, remove its page and its row.

A feature page is public like the rest of the repo. Write no address, tailnet domain, email address, or credential in it. Refer to hosts by MagicDNS name.

## Commands

- Enter the dev shell: `nix develop`
- Verify: `./scripts/verify.sh` runs `secrets`, `lint`, `fmt`, and `eval`. `./scripts/verify.sh all` adds `selftest`, `build`, and `vm`.
- Scan for leaks: `./scripts/check-secrets.sh`
- Format: `./scripts/verify.sh --fix fmt`
- Build one host: `nix build .#nixosConfigurations.<host>.config.system.build.toplevel`
- Deploy: `deploy .#<host>`. See `docs/deploy.md`.
- Install a new machine: see `docs/add-a-host.md`.

nix sees only files that git tracks. Run `git add -A` before you verify. `scripts/verify.sh` fails if a `.nix` file is untracked.

## Verification tiers

| Tier | What it proves | Checks it builds |
|---|---|---|
| `secrets` | No credential or private fact is in any commit, the index, or the work tree, and every file under `secrets/` is encrypted. | none |
| `lint` | No `specialArgs`, no import by path, and every nix block in the docs parses. | none |
| `fmt` | Every tracked `.nix` file is formatted with nixfmt. | none |
| `eval` | The whole flake evaluates, including every host and deploy node and the repo rules in `modules/lint.nix`. | `lint` |
| `selftest` | Every check above fails on a planted violation. | none |
| `build` | Every host's system builds, and every deploy-rs activation builds. | `toplevel-<host>`, `deploy-activate`, `deploy-schema` |
| `vm` | The `server` bundle boots in QEMU with sshd, Tailscale, and the admin keys. | `vm-test-server` |

After any change, run `./scripts/verify.sh`. Before you finish, run `./scripts/verify.sh all`. When you add a feature to the `server` bundle, add it to `serverFeatures` in `modules/core/server.nix` and set its `vmTests.<name>` in the feature's file. `vm-test-server` runs them.
