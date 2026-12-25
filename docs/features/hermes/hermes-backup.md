# Hermes backup

A nightly backup of everything the agent keeps. The `hermes-backup` feature lives in `modules/services/hermes/hermes-backup.nix`. It runs `hermes backup`, and it can upload the result to an off-site restic repository. The feature needs the [hermes feature](hermes.md), and it imports it.

## Why the servers back up HERMES_HOME

- **Git does not hold everything.** [hermes-brain](hermes-brain.md) covers identity, memory, skills, and cron jobs. Sessions (`state.db`), OAuth tokens (`auth.json`), and MCP sign-ins stay out of git, because they are binary, they grow without limit, or they are credentials.
- **`hermes backup` is safe on a running agent.** It copies the SQLite database through SQLite's own backup API, so the agent does not stop.
- **The off-site target is not chosen yet.** The restic steps are an option that is off, and the zips stay on the host until it is on.

## What the module sets

| Setting | Effect |
|---|---|
| `systemd.services.hermes-backup.serviceConfig.ExecStart` | Runs `hermes backup -o /var/lib/hermes/backups/<timestamp>.zip`, as the `hermes` user, with `HERMES_HOME` set as the Hermes module sets it. With restic on, it then runs `restic backup` on the zip and `restic forget --prune --group-by host,tags` with `nixlab.hermesBackup.restic.keep`, which is 7 daily, 4 weekly, and 6 monthly snapshots by default. Every zip has its own path, so restic's default grouping by host and path would keep every snapshot for ever. Last, it deletes zips older than `nixlab.hermesBackup.retentionDays`. The first run creates the restic repository, but only when `restic cat config` fails with exit code 10, which means that the repository does not exist. Any other failure, such as a lost network or bad credentials, stops the run with that exit code. Before the backup it sets the date of any file older than 1980 to 1980. Hermes copies its bundled skills from the Nix store, where every file is dated 1970, and a zip cannot hold that date. Without this, `hermes backup` calls the archive incomplete and exits 1. |
| `systemd.timers.hermes-backup.timerConfig.OnCalendar` | `*-*-* 03:00:00`. `timerConfig.Persistent` runs a missed backup at boot, and `timerConfig.RandomizedDelaySec` spreads the start by up to 30 minutes. `timers.hermes-backup.wantedBy` is `timers.target`. |
| `systemd.tmpfiles.rules` | Makes `/var/lib/hermes/backups` with mode 0700, owned by `hermes`. A zip holds `.env` and `auth.json`. |
| `sops.secrets.hermes-restic-repository.sopsFile` | `nixlab.hermes.secretsFile`, and only when `restic.enable` is on and that option is set. `hermes-restic-repository.owner` is the `hermes` user. The value is the repository, such as an `s3:` or `b2:` URL. |
| `sops.secrets.hermes-restic-password.sopsFile` | The same, for the restic password. `hermes-restic-password.owner` is `hermes`. |
| `sops.secrets.hermes-restic-env.sopsFile` | The same, for an environment file with the repository's credentials, and only when `restic.useEnvironmentSecret` is on. `hermes-restic-env.owner` is `hermes`. |
| `assertions` | Fails the build if restic is on and the repository or the password has no file. |

The unit also gets `environment.HOME`, `environment.HERMES_HOME`, `environment.HERMES_MANAGED`, `environment.BACKUP_DIR`, `environment.RETENTION_DAYS`, and `environment.RESTIC` (1 when restic is on), and `environment.RESTIC_KEEP` (the retention flags). With restic on, it gets `environment.RESTIC_REPOSITORY_FILE` and `environment.RESTIC_PASSWORD_FILE`, and `serviceConfig.EnvironmentFile` when there is a credentials file. `serviceConfig.Type`, `serviceConfig.User`, and `serviceConfig.Group` make it a one-shot that runs as `hermes`. It has a `hermes-backup.description`, and it waits for `network-online.target` (`hermes-backup.after`, `hermes-backup.wants`), because a missed backup runs at boot.

The module adds these options:

- `nixlab.hermesBackup.restic.enable` is off by default.
- `nixlab.hermesBackup.restic.repositoryFile`, `passwordFile`, and `environmentFile` are runtime paths. They default to the sops secrets above. A host sets them only to use other files, such as a test.
- `nixlab.hermesBackup.restic.useEnvironmentSecret` is off by default. Turn it on for a repository that needs credentials. Then the sops file must hold `hermes-restic-env`, and `environmentFile` defaults to it. A repository on the local disk needs neither.
- `nixlab.hermesBackup.restic.keep` is the list of retention flags for `restic forget`. A test sets one snapshot.
- `nixlab.hermesBackup.retentionDays` is how long a zip stays on the host. It is 7 days when restic is off and 2 days when it is on.

The sops file holds `hermes-restic-repository` and `hermes-restic-password`, and `hermes-restic-env` when `restic.useEnvironmentSecret` is on. Store the restic password in a password manager too. If the laptop and the host are both lost, sops cannot give it back.

## What the module does not set

- **No off-site target.** The restic steps stay off until a target is chosen.
- **No copy of the zips off the host while restic is off.** If the machine is lost, the zips go with it. Sessions and sign-ins are lost, and the agent comes back with its identity from [hermes-brain](hermes-brain.md).
- **No restore.** To restore, stop the agent, `restic restore` the latest zip, run `hermes import <zip>`, and start the agent. `hermes import` replaces files. It never restores the web app sign-in, so sign in again.

## Credentials must not delete

The agent has root on its machine, and the restic repository, its password, and its credentials are readable there. Whatever on the host can delete snapshots can also run `restic forget --prune`, or delete the bucket, and a bad command or a prompt injection would remove the off-site copy. So before restic is turned on:

- **The host's key can only append.** Use a B2 application key without `deleteFiles`, a `rest-server` started with `--append-only`, or an S3 key with object lock.
- **Prune runs from the laptop**, with a separate key that the host never holds. Set `nixlab.hermesBackup.restic.keep = [ ]`, so that the host's run does not call `restic forget --prune`, which an append-only key would refuse. The default of 7 daily, 4 weekly, and 6 monthly snapshots then applies only when someone runs `restic forget --prune --tag hermes --group-by host,tags --keep-daily 7 --keep-weekly 4 --keep-monthly 6` on the laptop.

## What depends on the backup

- **The retention rule.** With restic on, the delete step comes after the upload, so a run that fails to upload deletes nothing. The zip from that run stays only until the next run that succeeds. That run deletes every zip older than `retentionDays`, even one that never went off-site. Each zip is a full copy, so only the history between two good uploads is lost.
- **The host's disk.** A backup runs in a few seconds today. `state.db` grows with every conversation.
- **`vm-test-hermes`.** `vmTests.hermes-backup` in `modules/services/hermes/hermes-backup.nix` runs the unit with restic on, against a repository on the local disk, and checks the zip, the snapshot, the directory mode, and the retention. It runs the unit twice with `--keep-last 1` and checks that the first snapshot is forgotten.

## Common tasks

- To turn on the off-site copy, first read "Credentials must not delete" below. Create a bucket and an append-only key for it. Put `hermes-restic-repository`, `hermes-restic-password`, and `hermes-restic-env` in the host's sops file. Set `nixlab.hermesBackup.restic.enable = true`, `restic.useEnvironmentSecret = true`, and `restic.keep = [ ]` in the host module.
- To back up now, run `systemctl start hermes-backup`.
- To see the last run, run `journalctl -u hermes-backup`.
- To list the zips on the host, run `sudo ls -l /var/lib/hermes/backups`.
