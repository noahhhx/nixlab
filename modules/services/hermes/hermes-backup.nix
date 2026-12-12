{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.hermes-backup =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.nixlab.hermesBackup;
      hermes = config.nixlab.hermes;
      agent = config.services.hermes-agent;

      hasSecrets = hermes.secretsFile != null;
      backupDir = "${agent.stateDir}/backups";

      backup = pkgs.writeShellApplication {
        name = "hermes-backup";
        runtimeInputs = [
          agent.package
          pkgs.coreutils
          pkgs.findutils
          pkgs.restic
        ];
        text = ''
          # The zip holds .env and auth.json.
          umask 0077
          zip=$BACKUP_DIR/$(date -u +%Y%m%dT%H%M%SZ).zip

          # Hermes copies its bundled skills from the Nix store, where every file is
          # dated 1970. A zip cannot hold a date before 1980, so hermes backup
          # would report the archive as incomplete and exit 1.
          find "$HERMES_HOME" -type f -not -newermt 1980-01-02 -exec touch -d 1980-01-02 {} + || true

          hermes backup -o "$zip"

          if [ "$RESTIC" = 1 ]; then

            # Only a missing repository (exit code 10) is created. A network,
            # credential, or lock failure must not end in a confusing init error.
            rc=0
            restic cat config >/dev/null 2>&1 || rc=$?
            case $rc in
              0) ;;
              10) restic init ;;
              *)
                echo "hermes-backup: cannot read the restic repository (exit code $rc)" >&2
                exit "$rc"
                ;;
            esac

            restic backup --tag hermes "$zip"

            # Every zip has its own path, so the default grouping by host and
            # path would put each snapshot in a group of one and keep them all.
            # With no retention flags the host does not prune, for credentials that cannot delete.
            read -ra keep <<<"$RESTIC_KEEP"
            if [ "''${#keep[@]}" -gt 0 ]; then
              restic forget --prune --tag hermes --group-by host,tags "''${keep[@]}"
            fi
          fi

          # With restic on, this runs only after the upload worked.
          find "$BACKUP_DIR" -maxdepth 1 -name '*.zip' -mmin "+$((RETENTION_DAYS * 24 * 60))" -delete
        '';
      };
    in
    {
      imports = [ nixos.hermes ];

      options.nixlab.hermesBackup = {
        retentionDays = lib.mkOption {
          type = lib.types.ints.positive;
          default = if cfg.restic.enable then 2 else 7;
          defaultText = lib.literalExpression "if restic.enable then 2 else 7";
          description = "How many days a zip stays on the host. The zips are the only copy until restic is on, so the default is longer then.";
        };

        restic = {
          enable = lib.mkEnableOption "uploading each zip to a restic repository, and pruning the repository";

          repositoryFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = if hasSecrets then config.sops.secrets.hermes-restic-repository.path else null;
            defaultText = lib.literalExpression "the hermes-restic-repository secret";
            description = "A runtime path to a file that holds the restic repository, such as an s3 or b2 URL.";
          };

          passwordFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = if hasSecrets then config.sops.secrets.hermes-restic-password.path else null;
            defaultText = lib.literalExpression "the hermes-restic-password secret";
            description = "A runtime path to a file that holds the restic password.";
          };

          keep = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [
              "--keep-daily 7"
              "--keep-weekly 4"
              "--keep-monthly 6"
            ];
            description = "The retention flags for `restic forget`. Snapshots are grouped by host and tag, so each rule counts all the zips. With an empty list the host never forgets or prunes, which fits credentials that cannot delete. Prune from another machine then.";
          };

          useEnvironmentSecret = lib.mkEnableOption "the hermes-restic-env secret, for a repository that needs credentials such as AWS_ACCESS_KEY_ID. A repository on the local disk needs none, and then the sops file need not hold the key";

          environmentFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default =
              if hasSecrets && cfg.restic.useEnvironmentSecret then
                config.sops.secrets.hermes-restic-env.path
              else
                null;
            defaultText = lib.literalExpression "the hermes-restic-env secret, when useEnvironmentSecret is on";
            description = "A runtime path to an environment file with the credentials for the repository, such as AWS_ACCESS_KEY_ID. A repository on the local disk needs none.";
          };
        };
      };

      config = {
        # The secrets exist only when restic is on. A repository file and a password file are needed.
        sops.secrets = lib.mkMerge [
          (lib.mkIf (cfg.restic.enable && hasSecrets) {
            hermes-restic-repository = {
              sopsFile = hermes.secretsFile;
              owner = agent.user;
            };
            hermes-restic-password = {
              sopsFile = hermes.secretsFile;
              owner = agent.user;
            };
          })
          (lib.mkIf (cfg.restic.enable && hasSecrets && cfg.restic.useEnvironmentSecret) {
            hermes-restic-env = {
              sopsFile = hermes.secretsFile;
              owner = agent.user;
            };
          })
        ];

        assertions = [
          {
            assertion =
              !cfg.restic.enable || (cfg.restic.repositoryFile != null && cfg.restic.passwordFile != null);
            message = "nixlab.hermesBackup.restic.enable needs a repository and a password. Set nixlab.hermes.secretsFile, or set restic.repositoryFile and restic.passwordFile.";
          }
        ];

        # Zips hold the agent's secrets, so only the hermes user may enter the directory.
        systemd.tmpfiles.rules = [ "d ${backupDir} 0700 ${agent.user} ${agent.group} -" ];

        systemd.services.hermes-backup = {
          description = "Back up HERMES_HOME";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          environment = {
            HOME = agent.stateDir;
            HERMES_HOME = "${agent.stateDir}/.hermes";
            HERMES_MANAGED = "true";
            BACKUP_DIR = backupDir;
            RETENTION_DAYS = toString cfg.retentionDays;
            RESTIC = if cfg.restic.enable then "1" else "0";
            RESTIC_KEEP = lib.concatStringsSep " " cfg.restic.keep;
            RESTIC_REPOSITORY_FILE = lib.mkIf cfg.restic.enable cfg.restic.repositoryFile;
            RESTIC_PASSWORD_FILE = lib.mkIf cfg.restic.enable cfg.restic.passwordFile;
          };
          serviceConfig = {
            Type = "oneshot";
            User = agent.user;
            Group = agent.group;
            ExecStart = lib.getExe backup;
            EnvironmentFile = lib.mkIf (
              cfg.restic.enable && cfg.restic.environmentFile != null
            ) cfg.restic.environmentFile;
          };
        };

        systemd.timers.hermes-backup = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* 03:00:00";
            Persistent = true;
            RandomizedDelaySec = "30m";
          };
        };
      };
    };

  vmTests.hermes-backup = ''
    backups = "/var/lib/hermes/backups"

    machine.succeed("systemctl is-enabled hermes-backup.timer")
    assert machine.succeed(f"stat -c '%U %a' {backups}").strip() == "hermes 700"

    # A zip from three days ago is gone after the next run, because restic is on and keeps zips for two days.
    # A zip from one day ago stays.
    machine.succeed(f"touch -d '3 days ago' {backups}/old.zip && touch -d '1 day ago' {backups}/recent.zip")
    machine.succeed("systemctl start hermes-backup.service")
    machine.fail(f"test -e {backups}/old.zip")
    machine.succeed(f"test -e {backups}/recent.zip")

    # The new zip is a zip that holds HERMES_HOME, and restic has it.
    new = machine.succeed(f"ls {backups}/2*.zip").split()
    assert len(new) == 1, new
    assert machine.succeed(f"head -c 2 {new[0]}") == "PK"
    assert machine.succeed(f"stat -c %U {new[0]}").strip() == "hermes"
    def snapshot_count():
        out = machine.succeed(
            "sudo -u hermes env RESTIC_REPOSITORY_FILE=/etc/hermes-test/restic-repo"
            " RESTIC_PASSWORD_FILE=/etc/hermes-test/restic-password restic snapshots --json"
        )
        return out.count('"short_id"')

    assert snapshot_count() == 1

    # Every run backs up a zip with a new name. The test keeps one snapshot, so the second run must forget the first.
    machine.sleep(2)
    machine.succeed("systemctl start hermes-backup.service")
    assert len(machine.succeed(f"ls {backups}/2*.zip").split()) == 2
    assert snapshot_count() == 1
  '';
}
