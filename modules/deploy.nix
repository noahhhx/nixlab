{
  config,
  inputs,
  lib,
  ...
}:
let
  # Take the deploy-rs binary from nixpkgs so it comes from the binary cache,
  # and keep the library functions from the deploy-rs flake.
  deployLibFor =
    system:
    let
      pkgs = import inputs.nixpkgs { inherit system; };
      deployPkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [
          inputs.deploy-rs.overlays.default
          (_final: prev: {
            deploy-rs = {
              inherit (pkgs) deploy-rs;
              inherit (prev.deploy-rs) lib;
            };
          })
        ];
      };
    in
    deployPkgs.deploy-rs.lib;

  inherit (config.flake) nixosConfigurations;
in
{
  flake.deploy = {
    sshUser = "root";
    user = "root";
    nodes = lib.mapAttrs (
      name: host:
      let
        nixos = nixosConfigurations.${name};
      in
      {
        inherit (host.deploy) hostname;
        profiles.system.path = (deployLibFor nixos.pkgs.stdenv.hostPlatform.system).activate.nixos nixos;
      }
    ) config.hosts;
  };

  perSystem =
    { system, ... }:
    {
      # deploy-schema validates the node list. deploy-activate builds every
      # host's activation script.
      checks = (deployLibFor system).deployChecks config.flake.deploy;
    };
}
