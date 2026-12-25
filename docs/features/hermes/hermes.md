# Hermes

[Hermes Agent](https://hermes-agent.nousresearch.com) is a personal assistant that talks to me on Discord and in a web app. The `hermes` feature runs it as a systemd service. It lives in `modules/services/hermes/hermes.nix`. No host uses it yet. The `hermes-agent` host will add it, together with [hermes-brain](hermes-brain.md), [hermes-backup](hermes-backup.md), and [egress-lockdown](../egress-lockdown.md).

## Why the servers use Hermes

- **The module writes the configuration.** The `hermes-agent` flake input has a NixOS module. It renders `config.yaml` and `.env` from Nix and runs Hermes as the hardened `hermes-agent.service`.
- **Native mode, not a container.** A container's writable layer holds whatever the agent installs. It is in no repo and is lost when the container is recreated. Native mode keeps everything in `/var/lib/hermes`, where [hermes-backup](hermes-backup.md) can reach it.
- **The agent still gets root.** The service runs with `NoNewPrivileges` and `ProtectSystem=strict`, so `sudo` cannot work inside it. Its terminal tool therefore connects over SSH to a separate `agent` user, which has passwordless `sudo`. The Hermes process stays hardened, and its commands run unrestricted.

## What the module sets

| Setting | Effect |
|---|---|
| `services.hermes-agent.enable = true` | Runs `hermes-agent.service` as the `hermes` user, in native mode, with state in `/var/lib/hermes`. |
| `services.hermes-agent.addToSystemPackages = true` | Puts the `hermes` command on every user's `PATH` and exports `HERMES_HOME`. Run it as the service user, for example `sudo -u hermes hermes doctor`. |
| `services.hermes-agent.environmentFiles` | The decrypted `hermes-env` secret, when `nixlab.hermes.secretsFile` is set. It holds the API key, the Discord token and allowlist, and the web app sign-in. |
| `services.hermes-agent.extraPackages` | Adds `tar` to the service's `PATH`. The terminal backend copies skills to the `agent` user, and the agent's files back, with `tar -chf - … | ssh … tar xf -`, and the unit's `PATH` has no `tar` otherwise. The `hermes` wrapper already brings its own `ssh`, so the module adds none. |
| `services.hermes-agent.environment.TERMINAL_SSH_HOST` | `localhost`. |
| `services.hermes-agent.environment.TERMINAL_SSH_USER` | `agent`. |
| `services.hermes-agent.environment.TERMINAL_SSH_KEY` | `/var/lib/hermes/.ssh/id_ed25519`, the key that `hermes-ssh-key.service` makes. |
| `services.hermes-agent.settings.model.provider` | `opencode-go`. |
| `services.hermes-agent.settings.model.default` | `nixlab.hermes.model`, when it is set. |
| `services.hermes-agent.settings.terminal.backend` | `ssh`. |
| `services.hermes-agent.settings.terminal.cwd` | `~`, the home of the `agent` user. The module's default, the service's workspace, is a directory that `agent` cannot enter. |
| `services.hermes-agent.settings.webapp.enabled` | Turns on the web app. |
| `services.hermes-agent.settings.webapp.host` | `0.0.0.0`. The setting takes an IP and not a host name, and a Tailscale address must not go in this repo. Hermes accepts any `Host` header on this bind, so `http://hermes-agent:9120` works. |
| `services.hermes-agent.settings.webapp.port` | `9120`. |
| `sops.secrets.hermes-env.sopsFile` | `nixlab.hermes.secretsFile`. The secret exists only when the option is set. |
| `users.users.agent.isNormalUser` | The user that the terminal logs in as. |
| `users.users.agent.extraGroups` | `wheel`. The `users` feature turns off the `sudo` password for `wheel`. |
| `users.users.agent.description` | A label. |
| `services.openssh.authorizedKeysFiles` | Adds `/var/lib/hermes-ssh/%u`. The key for `agent` is there, and no other user has a file. |
| `systemd.services.hermes-ssh-key.script` | Makes the key pair if the private key is missing, then writes the public key for `agent`, valid from loopback only. The unit is a one-shot (`serviceConfig.Type`, `serviceConfig.RemainAfterExit`) with a `hermes-ssh-key.description`. It runs before `hermes-agent.service` (`hermes-ssh-key.before`), which requires it (`hermes-ssh-key.requiredBy`). Its `hermes-ssh-key.path` holds `ssh-keygen`. `serviceConfig.StateDirectory` is the root-owned `/var/lib/hermes-ssh`. |

The module adds two options:

- `nixlab.hermes.secretsFile` is the sops file for the host. The host sets it. The [hermes-brain](hermes-brain.md) and [hermes-backup](hermes-backup.md) features read their secrets from the same file.
- `nixlab.hermes.model` is the model ID. It has no default, so no personal choice is in the repo.

The sops file holds a `hermes-env` key. Its value is an environment file:

```
OPENCODE_GO_API_KEY=...
DISCORD_BOT_TOKEN=...
DISCORD_ALLOWED_USERS=...
HERMES_DASHBOARD_BASIC_AUTH_USERNAME=...
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=...
HERMES_DASHBOARD_BASIC_AUTH_SECRET=...
```

## What the module does not set

- **No firewall rule for the web app.** Port 9120 is closed on the LAN. The `tailscale` feature trusts `tailscale0`, so tailnet devices reach it. See [tailscale.md](../tailscale.md).
- **No Discord, model, or sign-in values.** They are secrets. They come from the sops file.
- **No container and no `backend.mode`.** `backend.mode` starts a separate dashboard process, which is not the web app.
- **No memory or identity.** The module's `hermesHomeFiles` option rewrites a file on every deploy, so it would erase what the agent learned. [hermes-brain](hermes-brain.md) owns `SOUL.md`, memories, skills, and cron jobs.
- **No `ProtectSystem` or `NoNewPrivileges` change.** The agent's root comes from the SSH terminal, not from loosening the unit.
- **No host.** A host file that imports this feature does not exist yet.

## What depends on Hermes

- **[hermes-brain](hermes-brain.md) and [hermes-backup](hermes-backup.md).** Both import this module and use its user, state directory, and package.
- **The `users` feature.** `agent` needs passwordless `sudo`, which `users` sets for `wheel`.
- **The `ssh` feature.** The terminal logs in to `sshd` on the same machine. `ssh` turns off password logins, which this feature does not need.
- **`vm-test-hermes`.** `modules/checks/vm-test-hermes.nix` boots all four agent features in one VM, with a dummy environment file and a second machine on a private address. `vmTests.hermes` in `modules/services/hermes/hermes.nix` checks that the service stays up with no network, that `hermes --version` runs, that the web app answers on the machine's own name, refuses a request without a session (401 for the API, a redirect to `/login` for a page), and accepts a sign-in with the dummy credentials, while the LAN cannot reach it, and that `hermes` can run `sudo true` as `agent` over SSH. It also runs Hermes's real SSH backend in a `systemd-run` sandbox (`NoNewPrivileges`, `ProtectSystem=strict`, `PrivateTmp`) with the service's environment. The backend uploads a skill through the tar pipe and runs `sudo true` as `agent`. Run it with `./scripts/verify.sh vm`.

## Common tasks

- To give a host the agent, import `config.flake.modules.nixos.hermes` in the host module and set `nixlab.hermes.secretsFile` to its sops file.
- To choose the model, set `nixlab.hermes.model`. List the IDs with `curl https://opencode.ai/zen/go/v1/models`.
- To change a Hermes setting for good, set it under `services.hermes-agent.settings` here. A key that the agent adds to `config.yaml` survives a deploy, but only on that disk.
- To update Hermes, run `nix flake update hermes-agent`, then `./scripts/verify.sh all`. The input does not follow `nixpkgs`, because Hermes pins its own Python.
