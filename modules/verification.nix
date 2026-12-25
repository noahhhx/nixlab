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
  options.vmTests = lib.mkOption {
    type = lib.types.attrsOf lib.types.lines;
    default = { };
    description = "Python test lines, keyed by feature. vm-test-server runs the lines of each server feature, and vm-test-hermes runs those of the Hermes features. Each feature sets its own, in its own file.";
  };

  config.perSystem =
    { pkgs, ... }:
    {
      formatter = pkgs.nixfmt;

      checks =
        lib.mapAttrs' (
          name: _host:
          lib.nameValuePair "toplevel-${name}" nixosConfigurations.${name}.config.system.build.toplevel
        ) config.hosts
        // {
          # Boots the server bundle in a VM and runs vmTests.<name> for every
          # feature in it. A server feature without vmTests fails here.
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
            ''
            + lib.concatMapStrings (
              name:
              config.vmTests.${name}
                or (throw "vm-test-server: server feature ${name} has no vmTests.${name}. Add the test lines next to flake.modules.nixos.${name}.")
            ) config.serverFeatures;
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
        meta.description = "Tiered verification (secrets, lint, fmt, eval, selftest, build, vm). See scripts/verify.sh.";
      };
    };
}
