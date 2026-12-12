# Hermes backup

A nightly backup of everything the agent keeps. The `hermes-backup` feature lives in `modules/services/hermes/hermes-backup.nix`. It runs `hermes backup`, and it can upload the result to an off-site restic repository. The feature needs the [hermes feature](hermes.md), and it imports it.

## Why the servers back up HERMES_HOME

- **Git does not hold everything.** [hermes-brain](hermes-brain.md) covers identity, memory, skills, and cron jobs. Sessions (`state.db`), OAuth tokens (`auth.json`), and MCP sign-ins stay out of git, because they are binary, they grow without limit, or they are credentials.
- **`hermes backup` is safe on a running agent.** It copies the SQLite database through SQLite's own backup API, so the agent does not stop.
- **The off-site target is not chosen yet.** The restic steps are an option that is off, and the zips stay on the host until it is on.

## What the module sets

| Setting | Effect |
|---|---|
| `systemd.services.hermes-backup.serviceConfig.ExecStart` | Runs `hermes backup -o /var/lib/hermes/backups/<timestamp>.zip`, as the `hermes` user, with `HERMES_HOME` set as the Hermes module sets it. With restic on, it then runs `restic backup` on the zip and `restic forget --prune --group-by host,tags` with `nixlab.hermesBackup.restic.keep`, which is 7 daily, 4 weekly, and 6 monthly snapshots by default. Every zip has its own path, so restic's default grouping by host and path would keep every snapshot for ever. Last, it deletes zips older than `nixlab.hermesBackup.retentionDays`. The first run creates the restic repository if it does not exist. Before the backup it sets the date of any file older than 1980 to 1980. Hermes copies its bundled skills from the Nix store, where every file is dated 1970, and a zip cannot hold that date. Without this, `hermes backup` calls the archive incomplete and exits 1. |
| `systemd.timers.hermes-backup.timerConfig.OnCalendar` | `*-*-* 03:00:00`. `timerConfig.Persistent` runs a missed backup at boot, and `timerConfig.RandomizedDelaySec` spreads the start by up to 30 minutes. `timers.hermes-backup.wantedBy` is `timers.target`. |
| `systemd.tmpfiles.rules` | Makes `/var/lib/hermes/backups` with mode 0700, owned by `hermes`. A zip holds `.env` and `auth.json`. |
| `sops.secrets.hermes-restic-repository.sopsFile` | `nixlab.hermes.secretsFile`, and only when `restic.enable` is on and that option is set. `hermes-restic-repository.owner` is the `hermes` user. The value is the repository, such as an `s3:` or `b2:` URL. |
| `sops.secrets.hermes-restic-password.sopsFile` | The same, for the restic password. `hermes-restic-password.owner` is `hermes`. |
| `sops.secrets.hermes-restic-env.sopsFile` | The same, for an environment file with the repository's credentials. `hermes-restic-env.owner` is `hermes`. |
| `assertions` | Fails the build if restic is on and the repository or the password has no file. |

The unit also gets `environment.HOME`, `environment.HERMES_HOME`, `environment.HERMES_MANAGED`, `environment.BACKUP_DIR`, `environment.RETENTION_DAYS`, and `environment.RESTIC` (1 when restic is on), and `environment.RESTIC_KEEP` (the retention flags). With restic on, it gets `environment.RESTIC_REPOSITORY_FILE` and `environment.RESTIC_PASSWORD_FILE`, and `serviceConfig.EnvironmentFile` when there is a credentials file. `serviceConfig.Type`, `serviceConfig.User`, and `serviceConfig.Group` make it a one-shot that runs as `hermes`. It has a `hermes-backup.description`.

The module adds these options:

- `nixlab.hermesBackup.restic.enable` is off by default.
- `nixlab.hermesBackup.restic.repositoryFile`, `passwordFile`, and `environmentFile` are runtime paths. They default to the three sops secrets above. A host sets them only to use other files, such as a test.
- `nixlab.hermesBackup.restic.keep` is the list of retention flags for `restic forget`. A test sets one snapshot.
- `nixlab.hermesBackup.retentionDays` is how long a zip stays on the host. It is 7 days when restic is off and 2 days when it is on.

The sops file holds `hermes-restic-repository`, `hermes-restic-password`, and `hermes-restic-env`. Store the restic password in a password manager too. If the laptop and the host are both lost, sops cannot give it back.

## What the module does not set

- **No off-site target.** The restic steps stay off until a target is chosen.
- **No copy of the zips off the host while restic is off.** If the machine is lost, the zips go with it. Sessions and sign-ins are lost, and the agent comes back with its identity from [hermes-brain](hermes-brain.md).
- **No restore.** To restore, stop the agent, `restic restore` the latest zip, run `hermes import <zip>`, and start the agent. `hermes import` replaces files. It never restores the web app sign-in, so sign in again.

## What depends on the backup

- **The retention rule.** With restic on, a zip that failed to upload is not deleted at the next run, because the delete step comes after the upload.
- **The host's disk.** A backup runs in a few seconds today. `state.db` grows with every conversation.
- **`vm-test-hermes`.** `vmTests.hermes-backup` in `modules/services/hermes/hermes-backup.nix` runs the unit with restic on, against a repository on the local disk, and checks the zip, the snapshot, the directory mode, and the retention. It runs the unit twice with `--keep-last 1` and checks that the first snapshot is forgotten.

## Common tasks

- To turn on the off-site copy, create a bucket and a key scoped to it. Put `hermes-restic-repository`, `hermes-restic-password`, and `hermes-restic-env` in the host's sops file. Set `nixlab.hermesBackup.restic.enable = true` in the host module.
- To back up now, run `systemctl start hermes-backup`.
- To see the last run, run `journalctl -u hermes-backup`.
- To list the zips on the host, run `sudo ls -l /var/lib/hermes/backups`.
