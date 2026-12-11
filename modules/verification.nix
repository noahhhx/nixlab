{
  config,
  lib,
  self,
  ...
}:
let
  inherit (config.flake) nixosConfigurations;
  inherit (config.flake.modules) nixos;
in
{
  perSystem =
    { pkgs, ... }:
    {
      formatter = pkgs.nixfmt;

      checks =
        lib.mapAttrs' (
          name: _host:
          lib.nameValuePair "toplevel-${name}" nixosConfigurations.${name}.config.system.build.toplevel
        ) config.hosts
        // {
          # Boots the server bundle in a VM. This checks the base every host
          # shares, before any host exists.
          vm-test-server = pkgs.testers.runNixOSTest {
            name = "server";
            node.pkgsReadOnly = false;
            nodes.machine = {
              imports = [ nixos.server ];
              system.stateVersion = "26.05";
            };
            testScript = ''
              start_all()
              machine.wait_for_unit("multi-user.target")
              machine.wait_for_unit("sshd.service")
              machine.wait_for_unit("tailscaled.service")

              sshd = machine.succeed("sshd -T").lower()
              assert "passwordauthentication no" in sshd, sshd
              assert "permitrootlogin prohibit-password" in sshd or "permitrootlogin without-password" in sshd, sshd

              machine.succeed("grep -q ssh-ed25519 /etc/ssh/authorized_keys.d/root")
              machine.succeed("grep -q ssh-ed25519 /etc/ssh/authorized_keys.d/noah")
              machine.succeed("id -nG noah | grep -qw wheel")
            '';
          };
        };

      devShells.default = pkgs.mkShell {
        packages = [
          pkgs.deploy-rs
          pkgs.nixos-anywhere
          pkgs.sops
          pkgs.age
          pkgs.ssh-to-age
          pkgs.nixfmt
          pkgs.gitleaks
        ];
        # Turns on the pre-commit secret check. See docs/secrets.md.
        shellHook = ''
          git config core.hooksPath .githooks
        '';
      };

      apps.verify = {
        type = "app";
        program = "${self}/scripts/verify.sh";
        meta.description = "Tiered verification (secrets, fmt, eval, build, vm). See AGENTS.md.";
      };
    };
}
