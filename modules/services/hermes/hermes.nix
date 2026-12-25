{ inputs, ... }:
{
  flake.modules.nixos.hermes =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.nixlab.hermes;
      agent = config.services.hermes-agent;

      # The agent's terminal commands run over SSH as the agent user, outside
      # the hardened service. The key belongs to the hermes user. The public
      # half goes where only root can write, because sshd refuses an
      # authorized-keys file under a directory that the group can write.
      sshKey = "${agent.stateDir}/.ssh/id_ed25519";
      authorizedKeysDir = "/var/lib/hermes-ssh";
    in
    {
      # The brain and backup features import this module too. The key lets the
      # module system load it once.
      key = "nixlab-hermes";
      imports = [ inputs.hermes-agent.nixosModules.default ];

      options.nixlab.hermes = {
        secretsFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "The sops file with this host's Hermes secrets. The host sets it. The hermes-env key holds the environment file for the service. The hermes-brain and hermes-backup features read their own keys from the same file.";
        };

        model = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "The model ID that the opencode-go provider serves. With null, Hermes uses its own default.";
        };
      };

      config = {
        services.hermes-agent = {
          enable = true;
          addToSystemPackages = true;
          environmentFiles = lib.optional (cfg.secretsFile != null) config.sops.secrets.hermes-env.path;

          # The Hermes wrapper brings its own ssh. The terminal backend copies
          # skills to the agent user, and back, with tar pipes.
          extraPackages = [ pkgs.gnutar ];

          environment = {
            TERMINAL_SSH_HOST = "localhost";
            TERMINAL_SSH_USER = "agent";
            TERMINAL_SSH_KEY = sshKey;
          };

          settings = lib.mkMerge [
            {
              model.provider = "opencode-go";

              terminal = {
                backend = "ssh";
                # The default is the workspace of the service, which the agent
                # user cannot enter. ~ is the home of the agent user.
                cwd = "~";
              };

              webapp = {
                enabled = true;
                host = "0.0.0.0";
                port = 9120;
              };
            }
            (lib.mkIf (cfg.model != null) { model.default = cfg.model; })
          ];
        };

        sops.secrets = lib.mkIf (cfg.secretsFile != null) {
          hermes-env.sopsFile = cfg.secretsFile;
        };

        users.users.agent = {
          isNormalUser = true;
          description = "Hermes terminal";
          extraGroups = [ "wheel" ];
        };

        services.openssh.authorizedKeysFiles = [ "${authorizedKeysDir}/%u" ];

        systemd.services.hermes-ssh-key = {
          description = "Hermes terminal SSH key";
          requiredBy = [ "hermes-agent.service" ];
          before = [ "hermes-agent.service" ];
          path = [
            pkgs.coreutils
            pkgs.openssh
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            StateDirectory = "hermes-ssh";
          };
          script = ''
            key=${sshKey}
            install -d -o ${agent.user} -g ${agent.group} -m 0700 "$(dirname "$key")"
            if [ ! -f "$key" ]; then
              rm -f "$key.new"
              ssh-keygen -q -t ed25519 -N "" -C hermes-terminal -f "$key.new"
              chown ${agent.user}:${agent.group} "$key.new"
              mv "$key.new.pub" "$key.pub"
              mv "$key.new" "$key"
            fi
            # Always rewrite the authorised key, so that it follows the private key.
            { printf 'from="127.0.0.1,::1" '; ssh-keygen -y -f "$key"; } > ${authorizedKeysDir}/agent.new
            chmod 0644 ${authorizedKeysDir}/agent.new
            mv ${authorizedKeysDir}/agent.new ${authorizedKeysDir}/agent
          '';
        };
      };
    };

  vmTests.hermes = ''
    import shlex

    machine.wait_for_unit("hermes-agent.service")
    machine.succeed("hermes --version")

    # No Discord or model API in the VM. The service must stay up without them.
    machine.sleep(15)
    machine.succeed("systemctl is-active hermes-agent.service")
    assert machine.succeed("systemctl show -p NRestarts --value hermes-agent.service").strip() == "0"

    # The web app answers to the machine's own name, and it requires a sign-in. A bad Host header would get a 4xx
    # from every path. Without a session the API answers 401 and a page redirects to /login. With the dummy
    # credentials from the environment file, a sign-in works and the session is accepted. The firewall keeps the LAN out.
    machine.wait_for_open_port(9120)
    web = "http://machine:9120"

    def web_get(path, opts=""):
        out = machine.succeed("curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 " + opts + " " + web + path)
        return out.split(" ", 1)[0], out.split(" ", 1)[1].strip()

    machine.wait_until_succeeds("curl -s -o /dev/null -w '%{http_code}' --max-time 10 " + web + "/api/auth/me | grep -qx 401", timeout=120)
    status, location = web_get("/")
    assert status == "302" and "/login" in location, (status, location)
    machine.succeed(
        "curl -sf --max-time 10 -c /tmp/web-jar -H 'Content-Type: application/json'"
        " -d '{\"provider\":\"basic\",\"username\":\"test\",\"password\":\"test\"}' " + web + "/auth/password-login"
    )
    assert web_get("/api/auth/me", "-b /tmp/web-jar")[0] == "200"
    machine.fail(
        "curl -sf --max-time 10 -H 'Content-Type: application/json'"
        " -d '{\"provider\":\"basic\",\"username\":\"test\",\"password\":\"wrong\"}' " + web + "/auth/password-login"
    )
    peer.succeed("nc -z machine 22")
    peer.fail("curl -sS --max-time 5 http://machine:9120/")

    # The terminal backend: hermes reaches the agent user over SSH, and the agent user is root-capable.
    machine.succeed("test -f /var/lib/hermes-ssh/agent")
    machine.succeed(
        "sudo -u hermes ssh -i /var/lib/hermes/.ssh/id_ed25519"
        " -o BatchMode=yes -o StrictHostKeyChecking=accept-new agent@localhost sudo true"
    )
    assert machine.succeed("stat -c '%U %a' /var/lib/hermes/.ssh/id_ed25519").strip() == "hermes 600"

    # The real SSH terminal backend, run in the sandbox and with the environment of the service. The
    # service's PATH and settings come from systemctl, and the Hermes wrapper's own PATH comes from
    # the wrapper script. The backend uploads a skill with a tar pipe, runs `sudo true` as the agent
    # user, and downloads the agent's files again when it closes.
    check = (
        "import logging\n"
        "logging.basicConfig(level=logging.WARNING)\n"
        "from terminal_backends.ssh import SSHEnvironment\n"
        "env = SSHEnvironment('localhost', 'agent', cwd='~', key_path='/var/lib/hermes/.ssh/id_ed25519')\n"
        "try:\n"
        "    r = env.execute('sudo true && echo sudo-ok && id -un')\n"
        "    print(r)\n"
        "    assert r['returncode'] == 0 and 'sudo-ok' in r['output'] and 'agent' in r['output'], r\n"
        "finally:\n"
        "    env.cleanup()\n"
    )
    machine.succeed("mkdir -p /etc/ssh-check && cat > /etc/ssh-check/check.py <<'EOF'\n" + check + "EOF")
    machine.succeed(
        "sed 's|^exec .*|exec \"$HERMES_PYTHON\" /etc/ssh-check/check.py|' $(readlink -f $(command -v hermes)) > /etc/ssh-check/run"
        " && chmod 755 /etc/ssh-check/run"
    )
    machine.succeed("sudo -u hermes bash -c 'mkdir -p /var/lib/hermes/.hermes/skills/m3check && echo skill > /var/lib/hermes/.hermes/skills/m3check/SKILL.md'")
    unit_env = shlex.split(machine.succeed("systemctl show -p Environment --value hermes-agent.service"))
    assert any(e.startswith("PATH=") for e in unit_env), unit_env
    out = machine.succeed(
        "systemd-run --wait --pipe --collect -p User=hermes -p Group=hermes -p UMask=0007"
        " -p NoNewPrivileges=yes -p ProtectSystem=strict -p PrivateTmp=yes"
        " -p ReadWritePaths=/var/lib/hermes -p WorkingDirectory=/var/lib/hermes"
        + "".join(" --setenv=" + shlex.quote(e) for e in unit_env)
        + " /etc/ssh-check/run 2>&1"
    )
    assert "sudo-ok" in out, out
    assert "sync failed" not in out and "Traceback" not in out, out
    assert machine.succeed("cat /home/agent/.hermes/skills/m3check/SKILL.md").strip() == "skill"
    machine.succeed("rm -rf /var/lib/hermes/.hermes/skills/m3check /home/agent/.hermes /etc/ssh-check")
  '';
}
