# Hermes brain

The agent keeps its identity and what it learns in a private git repo, the brain repo. The `hermes-brain` feature lives in `modules/services/hermes/hermes-brain.nix`. It clones the repo before the agent first starts, and it syncs the repo with the agent's files every hour. After a reinstall, the agent comes back with its identity, memory, skills, and scheduled jobs. The feature needs the [hermes feature](hermes.md), and it imports it.

## Why the agent uses a git repo

- **Readable and diffable.** `git log` is a history of what the agent learned.
- **It rebuilds on any machine.** The bootstrap clone restores the agent from the repo alone.
- **nixlab stays public.** The identity and the facts about me are personal, so they live only in the private repo. nixlab holds the repo's name and nothing else.

## How the files flow

HERMES_HOME holds real files, not links into the checkout. `hermes backup` skips symlinks, and the module's activation changes the owner and mode of the directories under HERMES_HOME, which would follow a link into the checkout. The checkout is `/var/lib/hermes/brain`, and the sync copies files between it and HERMES_HOME.

| Path in the repo | Owner | Direction |
|---|---|---|
| `SOUL.md` | me | repo to HERMES_HOME |
| `seed/USER.md` | me | repo to `memories/USER.md`, only when that file is missing |
| `memories/` | the agent | HERMES_HOME to repo |
| `skills/`, without the skills that ship with Hermes | the agent | HERMES_HOME to repo |
| `cron/jobs.json` | the agent | HERMES_HOME to repo |

A skill ships with Hermes when its name is in `skills/.bundled_manifest`. Files that start with a dot at the top of `skills/` are Hermes's own bookkeeping, and the sync skips them. The sync also skips `*.lock` files and dot files in `memories/`.

## What the module sets

| Setting | Effect |
|---|---|
| `systemd.services.hermes-brain-bootstrap.serviceConfig.ExecStart` | Runs `hermes-brain bootstrap`. If `/var/lib/hermes/brain` is already a checkout, it does nothing. Otherwise it clones the repo, then copies `SOUL.md`, `memories/`, `skills/`, and `cron/jobs.json` into HERMES_HOME, and seeds `memories/USER.md` if that file is missing. A failed clone is tried five times. |
| `systemd.services.hermes-brain-sync.serviceConfig.ExecStart` | Runs `hermes-brain sync`, described below. It refuses to run when there is no checkout. |
| `systemd.timers.hermes-brain-sync.timerConfig.OnCalendar` | `nixlab.hermesBrain.interval`, hourly by default. `timerConfig.Persistent` runs a missed sync at boot, and `timerConfig.RandomizedDelaySec` spreads the start. `timers.hermes-brain-sync.wantedBy` is `timers.target`. |
| `sops.secrets.hermes-brain-deploy-key.sopsFile` | `nixlab.hermes.secretsFile`. The secret is the private half of a GitHub deploy key with write access to the brain repo only. `hermes-brain-deploy-key.owner` is the `hermes` user. The secret exists only when `nixlab.hermes.secretsFile` is set. |
| `programs.ssh.knownHosts.github.com.publicKey` | The ed25519 host key that GitHub publishes, so the first clone needs no trust on first use. Check it against `https://api.github.com/meta`. |

Both units are one-shots that run as the `hermes` user, so the files end up owned by `hermes`. Their `serviceConfig.Type`, `serviceConfig.User`, and `serviceConfig.Group` are set for that, and they get `environment.HOME`, `environment.HERMES_HOME`, `environment.BRAIN_REPO`, `environment.BRAIN_DIR`, and `environment.BRAIN_DEPLOY_KEY`. The key path is empty when no secrets file is set. Both wait for `network-online.target` (`hermes-brain-bootstrap.after`, `hermes-brain-bootstrap.wants`, `hermes-brain-sync.wants`) and have a description (`hermes-brain-bootstrap.description`, `hermes-brain-sync.description`).

The bootstrap unit (`hermes-brain-bootstrap.requiredBy`, `hermes-brain-bootstrap.before`) must finish before `hermes-agent.service` starts. If it fails, the agent does not start. An agent that started with an empty identity would sync that empty state to the repo. `serviceConfig.RemainAfterExit` keeps the unit active, so a restart of the agent does not run it again. The sync unit runs after the bootstrap (`hermes-brain-sync.after`).

The sync does these steps in order:

1. Copy the agent-owned paths from HERMES_HOME into the checkout. `rsync --delete` is scoped to those paths.
2. `git add -A`, and commit if anything changed. The message names the number of files and lists them with their status.
3. `git pull --rebase`. On a conflict, it runs `git rebase --abort`, keeps the local commits, and exits non-zero. The unit fails, and `systemctl --failed` shows it. It never resets and never force-pushes. Resolve the conflict by hand in `/var/lib/hermes/brain`.
4. Copy `SOUL.md` into HERMES_HOME.
5. `git push`.

Step 1 comes before the pull so that the rebase starts from a clean tree.

The module adds two options:

- `nixlab.hermesBrain.repo` is the repo URL. The default is the brain repo on GitHub. A test sets a local path.
- `nixlab.hermesBrain.interval` is the sync interval, as a systemd calendar expression.

## What the module does not set

- **No secret and no personal content.** The deploy key is in the sops file under the key `hermes-brain-deploy-key`. The repo's URL is public.
- **No restart of the agent.** A changed `SOUL.md` reaches HERMES_HOME at the next sync. The agent reads it when it starts, so run `systemctl restart hermes-agent` to apply it.
- **No sessions and no sign-in state.** `state.db`, `auth.json`, and `mcp-tokens/` are not in git. [hermes-backup](hermes-backup.md) covers them.
- **No recovery from a conflict.** A conflict needs a person.

## What depends on the brain

- **The agent's start.** `hermes-agent.service` requires the bootstrap.
- **Enabling it on a host that already has state.** The bootstrap copies the repo over `SOUL.md`, `memories/`, `skills/`, and `cron/jobs.json` in HERMES_HOME. Do it before the agent's first start.
- **The brain repo's `.gitignore`.** It keeps `.env`, `auth.json`, `mcp-tokens/`, and `state.db*` out of git, in case anything puts them there.
- **`vm-test-hermes`.** `vmTests.hermes-brain` in `modules/services/hermes/hermes-brain.nix` runs the bootstrap, a sync, a `SOUL.md` change, and a conflict against a local bare repo.

## Common tasks

- To create the brain repo, make a private repo with `SOUL.md`, `seed/USER.md`, and a `.gitignore`. Add a deploy key with write access, and store the private key in the sops file as `hermes-brain-deploy-key`.
- To change the agent's identity, edit `SOUL.md` in a clone on the laptop and push. Run `systemctl start hermes-brain-sync`, then `systemctl restart hermes-agent`.
- To sync now, run `systemctl start hermes-brain-sync`.
- To see what the agent learned, run `git log -p` in the brain repo.
