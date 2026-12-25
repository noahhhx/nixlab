# Boots the agent features together in a VM. vm-test-server tests only the
# server bundle, and the agent features are not part of it.
{ config, lib, ... }:
let
  inherit (config.flake.modules) nixos;

  features = [
    "hermes"
    "hermes-brain"
    "hermes-backup"
    "egress-lockdown"
  ];
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.vm-test-hermes = pkgs.testers.runNixOSTest {
        name = "hermes";
        node.pkgsReadOnly = false;

        nodes.machine =
          { pkgs, ... }:
          {
            imports = [ nixos.server ] ++ map (n: nixos.${n}) features;
            system.stateVersion = "26.05";

            virtualisation.memorySize = 4096;
            virtualisation.cores = 2;

            # Fake credentials. The VM has no internet, so none of them is used.
            services.hermes-agent.environmentFiles = [
              (toString (
                pkgs.writeText "hermes-test.env" ''
                  OPENCODE_GO_API_KEY=not-a-key
                  DISCORD_BOT_TOKEN=not-a-token
                  DISCORD_ALLOWED_USERS=1
                  HERMES_DASHBOARD_BASIC_AUTH_USERNAME=test
                  HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=test
                ''
              ))
            ];
            nixlab.hermes.model = "test-model";

            # A global-style IPv6 address, as a home network's router would hand out.
            networking.interfaces.eth1.ipv6.addresses = [
              {
                address = "2001:db8::1";
                prefixLength = 64;
              }
            ];

            # The brain remote is a bare repo on the same disk, with the files that the repo owns.
            nixlab.hermesBrain = {
              repo = "/srv/brain-remote.git";
              interval = "yearly";
            };
            systemd.services.brain-remote = {
              requiredBy = [ "hermes-brain-bootstrap.service" ];
              before = [ "hermes-brain-bootstrap.service" ];
              path = [
                pkgs.git
                pkgs.coreutils
              ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
              };
              script = ''
                git init -q --bare -b main /srv/brain-remote.git
                git clone -q /srv/brain-remote.git /tmp/brain-seed
                cd /tmp/brain-seed
                mkdir -p seed memories
                echo "soul v1" > SOUL.md
                echo "seed user" > seed/USER.md
                echo "memory v1" > memories/MEMORY.md
                git add -A
                git -c user.name=test -c user.email=test@example.com commit -q -m seed
                git push -q origin HEAD:main
                chown -R hermes:hermes /srv/brain-remote.git
              '';
            };

            # Restic writes to the local disk.
            nixlab.hermesBackup.restic = {
              enable = true;
              repositoryFile = "/etc/hermes-test/restic-repo";
              passwordFile = "/etc/hermes-test/restic-password";
              keep = [ "--keep-last 1" ];
            };
            environment.etc."hermes-test/restic-repo".text = "/var/lib/hermes/restic-test";
            environment.etc."hermes-test/restic-password".text = "not-a-password";

            environment.systemPackages = [
              pkgs.git
              pkgs.restic
            ];
          };

        # Another machine on a private address, for the egress rule to block.
        nodes.peer =
          { pkgs, ... }:
          {
            system.stateVersion = "26.05";
            networking.interfaces.eth1.ipv6.addresses = [
              {
                address = "2001:db8::2";
                prefixLength = 64;
              }
            ];
            services.nginx = {
              enable = true;
              virtualHosts.default = {
                default = true;
                locations."/".return = "200 ok";
              };
            };
            networking.firewall.allowedTCPPorts = [
              53
              80
            ];
            systemd.services.fake-dns = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig.ExecStart = "${pkgs.netcat}/bin/nc -lk 53";
            };
          };

        testScript = ''
          start_all()
          machine.wait_for_unit("multi-user.target")
          peer.wait_for_unit("multi-user.target")
        ''
        + lib.concatMapStrings (
          name:
          config.vmTests.${name}
            or (throw "vm-test-hermes: feature ${name} has no vmTests.${name}. Add the test lines next to flake.modules.nixos.${name}.")
        ) features;
      };
    };
}
