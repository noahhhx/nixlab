{ config, lib, ... }:
{
  options.serverFeatures = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    description = "The flake.modules.nixos features in the server bundle. modules/hosts.nix adds the bundle to every host. vm-test-server runs vmTests.<name> for each.";
  };

  config = {
    serverFeatures = [
      "base"
      "users"
      "secrets"
      "disko"
      "ssh"
      "tailscale"
    ];

    flake.modules.nixos.server.imports = map (n: config.flake.modules.nixos.${n}) config.serverFeatures;
  };
}
