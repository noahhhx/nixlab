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

A skill ships with Hermes when its name is in `skills/.bundled_manifest`. Files that start with a dot at the top of `skills/` are Hermes's own bookkeeping, and the sync skips them. At any depth, the sync skips the directories that Hermes's own skill scan and backup skip: `.git`, `.github`, `.hub`, `.locks`, `.curator_backups`, `.hermes-dist`, `.cache`, `.venv`, `venv`, `node_modules`, `site-packages`, `__pycache__`, `.tox`, `.nox`, `.pytest_cache`, `.mypy_cache`, and `.ruff_cache`, and `*.pyc` files. A skill's own `.git` would otherwise become an empty link in the repo, and `node_modules` would stay in the history for good. The brain repo's `.gitignore` can list the same names as a second guard. The sync also skips `*.lock` files and dot files in `memories/`.

## What the module sets

| Setting | Effect |
|---|---|
| `systemd.services.hermes-brain-bootstrap.serviceConfig.ExecStart` | Runs `hermes-brain bootstrap`. If `HERMES_HOME/.brain-bootstrapped` exists, it does nothing. Otherwise it clones the repo, unless `/var/lib/hermes/brain` is already a complete checkout, and then copies `SOUL.md`, `memories/`, `skills/`, and `cron/jobs.json` into HERMES_HOME, and seeds `memories/USER.md` if that file is missing. The copy is the last step, and it writes the marker. A failed clone is tried five times, and a partial clone is cleared first. |
| `systemd.services.hermes-brain-sync.serviceConfig.ExecStart` | Runs `hermes-brain sync`, described below. It refuses to run, and exits non-zero, when `HERMES_HOME/.brain-bootstrapped` is missing. |
| `systemd.timers.hermes-brain-sync.timerConfig.OnCalendar` | `nixlab.hermesBrain.interval`, hourly by default. `timerConfig.Persistent` runs a missed sync at boot, and `timerConfig.RandomizedDelaySec` spreads the start. `timers.hermes-brain-sync.wantedBy` is `timers.target`. |
| `sops.secrets.hermes-brain-deploy-key.sopsFile` | `nixlab.hermes.secretsFile`. The secret is the private half of a GitHub deploy key with write access to the brain repo only. `hermes-brain-deploy-key.owner` is the `hermes` user. The secret exists only when `nixlab.hermes.secretsFile` is set. |
| `programs.ssh.knownHosts.github.com.publicKey` | The ed25519 host key that GitHub publishes, so the first clone needs no trust on first use. Check it against `https://api.github.com/meta`. |

Both units are one-shots that run as the `hermes` user, so the files end up owned by `hermes`. Their `serviceConfig.Type`, `serviceConfig.User`, and `serviceConfig.Group` are set for that, and they get `environment.HOME`, `environment.HERMES_HOME`, `environment.BRAIN_REPO`, `environment.BRAIN_DIR`, and `environment.BRAIN_DEPLOY_KEY`. The key path is empty when no secrets file is set. Both wait for `network-online.target` (`hermes-brain-bootstrap.after`, `hermes-brain-bootstrap.wants`, `hermes-brain-sync.wants`) and have a description (`hermes-brain-bootstrap.description`, `hermes-brain-sync.description`).

The bootstrap unit (`hermes-brain-bootstrap.requiredBy`, `hermes-brain-bootstrap.before`) must finish before `hermes-agent.service` starts. If it fails, the agent does not start. An agent that started with an empty identity would sync that empty state to the repo. `serviceConfig.RemainAfterExit` keeps the unit active, so a restart of the agent does not run it again.

The marker lives in HERMES_HOME and not in the checkout, so that the checkout never counts as done before the copy ends. If the bootstrap stops part way, or HERMES_HOME is wiped while the checkout survives, the next bootstrap copies in again. Without the marker, the sync would see an empty `memories/` and push the deletion of every memory file. After a wipe of HERMES_HOME, run `systemctl restart hermes-brain-bootstrap`. The sync unit runs after the bootstrap (`hermes-brain-sync.after`).

The sync does these steps in order:

1. Restore what I own. `git checkout HEAD -- SOUL.md seed README.md .gitignore` puts those paths back to HEAD, for the ones that exist, and `git clean -fd` removes every untracked file outside `memories/`, `skills/`, and `cron/`. The checkout is under the service's `ReadWritePaths`, so the agent can write there. Its writes to my files are discarded and never pushed.
2. Copy the agent-owned paths from HERMES_HOME into the checkout. `rsync --delete` is scoped to those paths.
3. Stage only `memories/`, `skills/`, and `cron/jobs.json`, and commit if anything changed. The message names the number of files and lists them with their status.
4. `git pull --rebase`. On a conflict, it runs `git rebase --abort`, keeps the local commits, and exits non-zero. The unit fails, and `systemctl --failed` shows it. It never resets and never force-pushes. Resolve the conflict by hand in `/var/lib/hermes/brain`.
5. Restore my files again, then copy `SOUL.md` into HERMES_HOME.
6. `git push`.

Steps 2 and 3 come before the pull so that the rebase starts from a clean tree.

The module adds two options:

- `nixlab.hermesBrain.repo` is the repo URL. The default is the brain repo on GitHub. A test sets a local path.
- `nixlab.hermesBrain.interval` is the sync interval, as a systemd calendar expression.

## What the module does not set

- **No secret and no personal content.** The deploy key is in the sops file under the key `hermes-brain-deploy-key`. The repo's URL is public.
- **No restart of the agent.** A changed `SOUL.md` reaches HERMES_HOME at the next sync. The agent reads it when it starts, so run `systemctl restart hermes-agent` to apply it.
- **No sessions and no sign-in state.** `state.db`, `auth.json`, and `mcp-tokens/` are not in git. [hermes-backup](hermes-backup.md) covers them.
- **No recovery from a conflict.** A conflict needs a person. See "Resolve a conflict" below.
- **No protection from a rewrite of the history.** GitHub's protection against a force-push is not available on this private repo, because it is on the free plan. Rulesets return 403 "Upgrade to GitHub Pro". The deploy key has write access, so an agent that turned hostile could rewrite the brain's history. The nightly zip of [hermes-backup](hermes-backup.md) and the clones on the laptop are the copies that survive. Keep a clone on the laptop, and pull it now and then.
- **No edits to `memories/` from the laptop.** The agent's paths flow one way. An edit to `memories/` in a clone is replaced by the host's copy at the next sync, and a change to `seed/USER.md` does nothing after the first bootstrap. To change a memory, edit it on the host, in HERMES_HOME.

## What depends on the brain

- **The agent's start.** `hermes-agent.service` requires the bootstrap.
- **Enabling it on a host that already has state.** The bootstrap copies the repo over `SOUL.md`, `memories/`, `skills/`, and `cron/jobs.json` in HERMES_HOME. Do it before the agent's first start.
- **The brain repo's `.gitignore`.** It keeps `.env`, `auth.json`, `mcp-tokens/`, and `state.db*` out of git, in case anything puts them there.
- **`vm-test-hermes`.** `vmTests.hermes-brain` in `modules/services/hermes/hermes-brain.nix` runs the bootstrap, a sync, a `SOUL.md` change, writes by the agent into the checkout, a wiped HERMES_HOME, a partial clone, and a conflict against a local bare repo.

## Common tasks

- To create the brain repo, make a private repo with `SOUL.md`, `seed/USER.md`, and a `.gitignore`. Add a deploy key with write access, and store the private key in the sops file as `hermes-brain-deploy-key`.
- To change the agent's identity, edit `SOUL.md` in a clone on the laptop and push. Run `systemctl start hermes-brain-sync`, then `systemctl restart hermes-agent`.
- Resolve a conflict. Run git as `hermes`, with the deploy key, and never as root. A root-owned object or index file in the checkout makes every later sync fail, and the push needs the key. Define the command, then rebase by hand:

  ```
  bgit() {
    sudo -u hermes env HOME=/var/lib/hermes GIT_EDITOR=true \
      GIT_SSH_COMMAND='ssh -i /run/secrets/hermes-brain-deploy-key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o BatchMode=yes' \
      GIT_AUTHOR_NAME=hermes-agent GIT_AUTHOR_EMAIL=hermes-agent@localhost \
      GIT_COMMITTER_NAME=hermes-agent GIT_COMMITTER_EMAIL=hermes-agent@localhost \
      git -C /var/lib/hermes/brain "$@"
  }
  bgit pull --rebase origin main
  # Edit the conflicted files as hermes, for example with: sudo -u hermes nano /var/lib/hermes/brain/memories/MEMORY.md
  bgit add memories skills cron/jobs.json
  bgit rebase --continue
  bgit push origin HEAD:main
  sudo -u hermes rsync -r /var/lib/hermes/brain/memories/ /var/lib/hermes/.hermes/memories/
  sudo -u hermes rsync -r /var/lib/hermes/brain/skills/ /var/lib/hermes/.hermes/skills/
  systemctl start hermes-brain-sync
  ```

  The two `rsync` lines come before the sync, because the sync copies from HERMES_HOME into the checkout, and the old files there would undo the merge.
- To sync now, run `systemctl start hermes-brain-sync`.
- To see what the agent learned, run `git log -p` in the brain repo.
