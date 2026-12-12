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

          # The terminal runs ssh and nothing else of openssh.
          extraPackages = [ pkgs.openssh ];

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
    machine.wait_for_unit("hermes-agent.service")
    machine.succeed("hermes --version")

    # No Discord or model API in the VM. The service must stay up without them.
    machine.sleep(15)
    machine.succeed("systemctl is-active hermes-agent.service")
    assert machine.succeed("systemctl show -p NRestarts --value hermes-agent.service").strip() == "0"

    # The web app answers to the machine's own name. Without a network the gateway stays in
    # its starting state, so the answer can be 503. A bad Host header would get a 4xx instead.
    # The firewall keeps the LAN out.
    machine.wait_for_open_port(9120)
    code = machine.succeed("curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://machine:9120/").strip()
    assert code in ["200", "302", "401", "503"], code
    peer.succeed("nc -z machine 22")
    peer.fail("curl -sS --max-time 5 http://machine:9120/")

    # The terminal backend: hermes reaches the agent user over SSH, and the agent user is root-capable.
    machine.succeed("test -f /var/lib/hermes-ssh/agent")
    machine.succeed(
        "sudo -u hermes ssh -i /var/lib/hermes/.ssh/id_ed25519"
        " -o BatchMode=yes -o StrictHostKeyChecking=accept-new agent@localhost sudo true"
    )
    assert machine.succeed("stat -c '%U %a' /var/lib/hermes/.ssh/id_ed25519").strip() == "hermes 600"
  '';
}
