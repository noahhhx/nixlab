{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.hermes-brain =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.nixlab.hermesBrain;
      hermes = config.nixlab.hermes;
      agent = config.services.hermes-agent;

      hasSecrets = hermes.secretsFile != null;

      # The whole logic, as one script that the units call. The units pass it
      # their settings as environment variables, so it runs the same way in a
      # test.
      brain = pkgs.writeShellApplication {
        name = "hermes-brain";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.findutils
          pkgs.gawk
          pkgs.git
          pkgs.gnugrep
          pkgs.gnused
          pkgs.openssh
          pkgs.rsync
        ];
        text = ''
          # Files that the agent writes get the group write bit, like the rest of HERMES_HOME.
          umask 0007

          : "$BRAIN_REPO" "$BRAIN_DIR" "$HERMES_HOME"
          deploy_key=''${BRAIN_DEPLOY_KEY:-}
          if [ -n "$deploy_key" ]; then
            export GIT_SSH_COMMAND="ssh -i $deploy_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o BatchMode=yes"
          fi
          export GIT_AUTHOR_NAME=hermes-agent GIT_AUTHOR_EMAIL=hermes-agent@localhost
          export GIT_COMMITTER_NAME=hermes-agent GIT_COMMITTER_EMAIL=hermes-agent@localhost

          rsync_home() {
            rsync -rtm --chmod=Dug+rwx,Fug+rw,o-rwx "$@"
          }

          # Copies one file when its content differs.
          copy_file() {
            local src=$1 dst=$2
            [ -f "$src" ] || return 0
            if ! cmp -s "$src" "$dst"; then
              mkdir -p "$(dirname "$dst")"
              install -m 0660 "$src" "$dst"
            fi
          }

          # rsync excludes for the skills that ship with Hermes. Hermes lists
          # them in skills/.bundled_manifest, one name:hash per line. Its
          # bookkeeping files in the top of skills/ start with a dot.
          bundled_excludes() {
            local skills=$HERMES_HOME/skills manifest=$HERMES_HOME/skills/.bundled_manifest
            echo '/.*'
            # What Hermes's own skill scan and backup skip: version control, dependencies, and caches.
            printf '%s\n' .git .github .hub .locks .curator_backups .hermes-dist .cache \
              .venv venv node_modules site-packages __pycache__ '*.pyc' \
              .tox .nox .pytest_cache .mypy_cache .ruff_cache
            [ -f "$manifest" ] || return 0
            local names md dir name
            names=$(sed 's/:.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' "$manifest")
            while IFS= read -r -d "" md; do
              dir=$(dirname "$md")
              name=$(head -n 20 "$md" | sed -n '/^name:/{s/^name:[[:space:]]*//;p;q}' | tr -d "\"'")
              if grep -qxF -e "$(basename "$dir")" <<<"$names" ||
                { [ -n "$name" ] && grep -qxF -e "$name" <<<"$names"; }; then
                echo "/''${dir#"$skills"/}/"
              fi
            done < <(find "$skills" -mindepth 2 -name SKILL.md -not -path "$skills/.*" -print0)
          }

          # The files that the agent owns, from HERMES_HOME into the checkout.
          agent_state_to_repo() {
            local exclude
            if [ -d "$HERMES_HOME/memories" ]; then
              mkdir -p "$BRAIN_DIR/memories"
              rsync_home --delete --exclude='.*' --exclude='*.lock' "$HERMES_HOME/memories/" "$BRAIN_DIR/memories/"
            fi
            if [ -d "$HERMES_HOME/skills" ]; then
              mkdir -p "$BRAIN_DIR/skills"
              exclude=$(mktemp)
              bundled_excludes >"$exclude"
              rsync_home --delete --exclude-from="$exclude" "$HERMES_HOME/skills/" "$BRAIN_DIR/skills/"
              rm -f "$exclude"
            fi
            copy_file "$HERMES_HOME/cron/jobs.json" "$BRAIN_DIR/cron/jobs.json"
          }

          # The marker says that the copy into HERMES_HOME finished. It lives in
          # HERMES_HOME, so a wiped HERMES_HOME gets a fresh copy, and no sync
          # runs against a home that never got one.
          marker=$HERMES_HOME/.brain-bootstrapped

          bootstrap() {
            if [ -f "$marker" ]; then
              echo "hermes-brain: HERMES_HOME is already bootstrapped, nothing to do"
              return 0
            fi

            # A checkout without a marker is complete, because it moves into
            # place only after the clone finishes. Anything else is a partial
            # clone, which is cleared and cloned again.
            if ! git -C "$BRAIN_DIR" rev-parse --git-dir >/dev/null 2>&1; then
              local attempt
              for attempt in 1 2 3 4 5; do
                rm -rf "$BRAIN_DIR.new"
                if git -c init.defaultBranch=main clone --quiet "$BRAIN_REPO" "$BRAIN_DIR.new"; then
                  break
                fi
                if [ "$attempt" = 5 ]; then
                  echo "hermes-brain: cannot clone $BRAIN_REPO" >&2
                  exit 1
                fi
                sleep 10
              done
              rm -rf "$BRAIN_DIR"
              mv "$BRAIN_DIR.new" "$BRAIN_DIR"
            fi

            # The copy is the last step. The marker is the commit point.
            mkdir -p "$HERMES_HOME"
            copy_file "$BRAIN_DIR/SOUL.md" "$HERMES_HOME/SOUL.md"
            local dir
            for dir in memories skills; do
              if [ -d "$BRAIN_DIR/$dir" ]; then
                mkdir -p "$HERMES_HOME/$dir"
                rsync_home "$BRAIN_DIR/$dir/" "$HERMES_HOME/$dir/"
              fi
            done
            copy_file "$BRAIN_DIR/cron/jobs.json" "$HERMES_HOME/cron/jobs.json"
            if [ ! -e "$HERMES_HOME/memories/USER.md" ]; then
              copy_file "$BRAIN_DIR/seed/USER.md" "$HERMES_HOME/memories/USER.md"
            fi
            : >"$marker.new"
            mv "$marker.new" "$marker"
          }

          # The paths that I own go back to what HEAD has, and every untracked
          # file outside the agent's paths goes. The agent can write in the
          # checkout, and none of that may reach the repo.
          discard_foreign_changes() {
            local path
            for path in SOUL.md seed README.md .gitignore; do
              if git cat-file -e "HEAD:$path" 2>/dev/null; then
                git checkout --quiet HEAD -- "$path"
              fi
            done
            git clean --quiet -fd -- . ':(exclude)memories' ':(exclude)skills' ':(exclude)cron'
          }

          sync_state() {
            if [ ! -f "$marker" ] || [ ! -d "$BRAIN_DIR/.git" ]; then
              echo "hermes-brain: HERMES_HOME is not bootstrapped. Run the bootstrap first." >&2
              exit 1
            fi
            cd "$BRAIN_DIR"

            discard_foreign_changes

            # Commit the agent's state first, so that the rebase starts from a clean tree.
            # Only the agent's paths are staged.
            agent_state_to_repo
            local path
            for path in memories skills cron/jobs.json; do
              if [ -e "$path" ] || git ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
                git add -A -- "$path"
              fi
            done
            if ! git diff --cached --quiet; then
              local changes
              changes=$(git diff --cached --name-status)
              {
                echo "Sync agent state ($(printf '%s\n' "$changes" | wc -l) files)"
                echo
                printf '%s\n' "$changes" | sed -n '1,50p'
              } | git commit --quiet -F -
            fi

            local branch rc=0
            branch=$(git symbolic-ref --short HEAD)
            git ls-remote --exit-code --heads origin "$branch" >/dev/null || rc=$?
            case $rc in
              0)
                if ! git pull --rebase --quiet origin "$branch"; then
                  git rebase --abort || true
                  echo "hermes-brain: the pull conflicts with the local state. Kept the local commits, did not push. Resolve it in $BRAIN_DIR." >&2
                  exit 1
                fi
                ;;
              2) echo "hermes-brain: origin has no $branch yet" ;;
              *)
                echo "hermes-brain: cannot reach origin" >&2
                exit 1
                ;;
            esac

            # SOUL.md is the one file that flows from the repo into HERMES_HOME.
            discard_foreign_changes
            copy_file "$BRAIN_DIR/SOUL.md" "$HERMES_HOME/SOUL.md"

            git push --quiet origin "HEAD:refs/heads/$branch"
          }

          case ''${1:-} in
            bootstrap) bootstrap ;;
            sync) sync_state ;;
            *)
              echo "usage: hermes-brain bootstrap|sync" >&2
              exit 2
              ;;
          esac
        '';
      };

      unit = command: {
        environment = {
          HOME = agent.stateDir;
          HERMES_HOME = "${agent.stateDir}/.hermes";
          BRAIN_REPO = cfg.repo;
          BRAIN_DIR = "${agent.stateDir}/brain";
          BRAIN_DEPLOY_KEY = lib.optionalString hasSecrets config.sops.secrets.hermes-brain-deploy-key.path;
        };
        serviceConfig = {
          Type = "oneshot";
          User = agent.user;
          Group = agent.group;
          ExecStart = "${lib.getExe brain} ${command}";
        };
      };
    in
    {
      imports = [ nixos.hermes ];

      options.nixlab.hermesBrain = {
        repo = lib.mkOption {
          type = lib.types.str;
          default = "git@github.com:noahhhx/hermes-brain.git";
          description = "The git remote of the brain repo, which holds the agent's identity and learned state. Anything git accepts works, which lets a test use a local path.";
        };

        interval = lib.mkOption {
          type = lib.types.str;
          default = "hourly";
          description = "A systemd calendar expression. The sync runs this often.";
        };
      };

      config = {
        # The deploy key has write access to the brain repo and nothing else.
        sops.secrets = lib.mkIf hasSecrets {
          hermes-brain-deploy-key = {
            sopsFile = hermes.secretsFile;
            owner = agent.user;
          };
        };

        # The published GitHub host key, so the first clone needs no trust on first use.
        # Check it against https://api.github.com/meta.
        programs.ssh.knownHosts."github.com".publicKey =
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

        # Hermes does not start until the checkout exists, so that an agent
        # never starts with an empty identity and syncs that to the repo.
        systemd.services.hermes-brain-bootstrap = lib.mkMerge [
          (unit "bootstrap")
          {
            description = "Clone the Hermes brain repo into HERMES_HOME";
            requiredBy = [ "hermes-agent.service" ];
            before = [ "hermes-agent.service" ];
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            serviceConfig.RemainAfterExit = true;
          }
        ];

        systemd.services.hermes-brain-sync = lib.mkMerge [
          (unit "sync")
          {
            description = "Sync HERMES_HOME with the Hermes brain repo";
            after = [
              "network-online.target"
              "hermes-brain-bootstrap.service"
            ];
            wants = [ "network-online.target" ];
          }
        ];

        systemd.timers.hermes-brain-sync = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = cfg.interval;
            Persistent = true;
            RandomizedDelaySec = "5m";
          };
        };
      };
    };

  vmTests.hermes-brain = ''
    import shlex

    home = "/var/lib/hermes/.hermes"
    checkout = "/var/lib/hermes/brain"
    remote = "/srv/brain-remote.git"

    def as_hermes(cmd):
        return machine.succeed("sudo -u hermes bash -c " + shlex.quote(cmd))

    def remote_git(args):
        return as_hermes(f"git -C {remote} {args}")

    # Bootstrap cloned the repo and copied what the repo owns and what the agent owns.
    machine.wait_for_unit("hermes-brain-bootstrap.service")
    machine.succeed(f"test -d {checkout}/.git")
    assert machine.succeed(f"cat {home}/SOUL.md").strip() == "soul v1"
    assert machine.succeed(f"cat {home}/memories/USER.md").strip() == "seed user"
    assert machine.succeed(f"cat {home}/memories/MEMORY.md").strip() == "memory v1"
    assert machine.succeed(f"stat -c %U {home}/SOUL.md {home}/memories/USER.md").split() == ["hermes", "hermes"]
    machine.wait_for_unit("hermes-agent.service")

    # Bootstrap does nothing once HERMES_HOME has its marker.
    machine.succeed(f"test -f {home}/.brain-bootstrapped")
    as_hermes(f"echo local > {checkout}/.git/marker")
    machine.succeed("systemctl restart hermes-brain-bootstrap.service")
    machine.succeed(f"test -f {checkout}/.git/marker")
    machine.wait_for_unit("hermes-agent.service")

    # The agent learns a fact, writes a skill, and keeps a bundled skill. The sync commits the first two.
    as_hermes(f"echo 'learned a fact' > {home}/memories/MEMORY.md")
    as_hermes(f"mkdir -p {home}/skills/mine {home}/skills/cat/bundled-one")
    as_hermes(f"echo 'my skill' > {home}/skills/mine/SKILL.md")
    as_hermes(f"printf -- '---\nname: bundled-one\n---\n' > {home}/skills/cat/bundled-one/SKILL.md")
    as_hermes(f"printf 'bundled-one:abc123\n' > {home}/skills/.bundled_manifest")
    as_hermes(f"mkdir -p {home}/cron && echo '[]' > {home}/cron/jobs.json")
    machine.succeed("systemctl start hermes-brain-sync.service")
    log = remote_git("log --format=%s")
    assert "Sync agent state" in log, log
    assert remote_git("show HEAD:memories/MEMORY.md").strip() == "learned a fact"
    assert remote_git("show HEAD:skills/mine/SKILL.md").strip() == "my skill"
    assert remote_git("show HEAD:cron/jobs.json").strip() == "[]"
    files = remote_git("ls-tree -r --name-only HEAD")
    assert "bundled-one" not in files and ".bundled_manifest" not in files, files
    assert "memories/MEMORY.md" in remote_git("show --stat --format=%b HEAD")

    # A second sync with no change adds no commit.
    count = remote_git("rev-list --count HEAD")
    machine.succeed("systemctl start hermes-brain-sync.service")
    assert remote_git("rev-list --count HEAD") == count

    # I edit SOUL.md in another clone. The next sync brings it into HERMES_HOME.
    as_hermes("git clone -q " + remote + " /tmp/laptop")
    as_hermes("cd /tmp/laptop && echo 'soul v2' > SOUL.md && git -c user.name=me -c user.email=me@example.com commit -qam soul && git push -q origin HEAD")
    machine.succeed("systemctl start hermes-brain-sync.service")
    assert machine.succeed(f"cat {home}/SOUL.md").strip() == "soul v2"
    assert machine.succeed(f"stat -c %U {home}/SOUL.md").strip() == "hermes"

    # The agent writes into the checkout. Noah's files go back to HEAD, strays go, and none of it is pushed.
    remote_head = remote_git("rev-parse HEAD")
    as_hermes(f"echo 'agent soul' > {checkout}/SOUL.md && echo 'agent seed' > {checkout}/seed/USER.md && echo stray > {checkout}/stray.txt")
    as_hermes(f"mkdir -p {checkout}/newdir && echo stray > {checkout}/newdir/file")
    machine.succeed("systemctl start hermes-brain-sync.service")
    assert remote_git("rev-parse HEAD") == remote_head
    assert as_hermes(f"cat {checkout}/SOUL.md").strip() == "soul v2"
    assert as_hermes(f"cat {checkout}/seed/USER.md").strip() == "seed user"
    machine.succeed(f"test ! -e {checkout}/stray.txt -a ! -e {checkout}/newdir")
    assert machine.succeed(f"cat {home}/SOUL.md").strip() == "soul v2"

    # A skill with a git directory, dependencies, and caches syncs without them.
    as_hermes(f"mkdir -p {home}/skills/heavy/.git {home}/skills/heavy/node_modules/x {home}/skills/heavy/__pycache__ {home}/skills/heavy/.venv {home}/skills/heavy/scripts")
    as_hermes(f"echo skill > {home}/skills/heavy/SKILL.md && echo code > {home}/skills/heavy/scripts/run.sh")
    as_hermes(f"echo x > {home}/skills/heavy/.git/HEAD && echo x > {home}/skills/heavy/node_modules/x/i.js && echo x > {home}/skills/heavy/__pycache__/a.pyc && echo x > {home}/skills/heavy/.venv/pyvenv.cfg")
    machine.succeed("systemctl start hermes-brain-sync.service")
    files = remote_git("ls-tree -r --name-only HEAD skills/heavy")
    assert sorted(files.split()) == ["skills/heavy/SKILL.md", "skills/heavy/scripts/run.sh"], files

    # A wiped HERMES_HOME must not turn into a push that deletes the memories. Without the marker the sync refuses.
    remote_head = remote_git("rev-parse HEAD")
    as_hermes(f"rm -rf {home}/memories && mkdir {home}/memories && rm {home}/.brain-bootstrapped")
    machine.fail("systemctl start hermes-brain-sync.service")
    assert remote_git("rev-parse HEAD") == remote_head
    # The bootstrap copies in again from the checkout, which it keeps, and then the sync keeps the memories.
    machine.succeed("systemctl restart hermes-brain-bootstrap.service")
    machine.succeed(f"test -f {checkout}/.git/marker")
    machine.wait_for_unit("hermes-agent.service")
    assert machine.succeed(f"cat {home}/memories/MEMORY.md").strip() == "learned a fact"
    machine.succeed("systemctl start hermes-brain-sync.service")
    assert remote_git("show HEAD:memories/MEMORY.md").strip() == "learned a fact"
    as_hermes(f"rm {checkout}/.git/marker")

    # A partial clone is cleared and cloned again.
    as_hermes(f"rm -rf {home}/memories {home}/.brain-bootstrapped {checkout}/.git")
    machine.fail("systemctl start hermes-brain-sync.service")
    machine.succeed("systemctl restart hermes-brain-bootstrap.service")
    machine.succeed(f"test -d {checkout}/.git")
    assert machine.succeed(f"cat {home}/memories/MEMORY.md").strip() == "learned a fact"
    machine.succeed("systemctl start hermes-brain-sync.service")
    assert remote_git("show HEAD:memories/MEMORY.md").strip() == "learned a fact"
    machine.wait_for_unit("hermes-agent.service")

    # A conflict aborts the rebase, keeps the local commit, and fails the unit.
    as_hermes("cd /tmp/laptop && git pull -q --rebase origin main && echo 'laptop edit' > memories/MEMORY.md && git -c user.name=me -c user.email=me@example.com commit -qam mem && git push -q origin HEAD")
    as_hermes(f"echo 'agent edit' > {home}/memories/MEMORY.md")
    remote_head = remote_git("rev-parse HEAD")
    machine.fail("systemctl start hermes-brain-sync.service")
    machine.succeed(f"test ! -e {checkout}/.git/rebase-merge -a ! -e {checkout}/.git/rebase-apply")
    assert remote_git("rev-parse HEAD") == remote_head
    assert as_hermes(f"git -C {checkout} show HEAD:memories/MEMORY.md").strip() == "agent edit"
    assert machine.succeed(f"cat {home}/memories/MEMORY.md").strip() == "agent edit"
  '';
}
