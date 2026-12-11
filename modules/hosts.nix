{
  config,
  inputs,
  lib,
  ...
}:
{
  options.hosts = lib.mkOption {
    description = "Every server in the fleet, keyed by host name. Each entry becomes a nixosConfiguration and a deploy-rs node.";
    default = { };
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            module = lib.mkOption {
              type = lib.types.deferredModule;
              description = "The complete NixOS module for the host: the feature modules it imports and its own settings.";
            };

            deploy.hostname = lib.mkOption {
              type = lib.types.str;
              default = name;
              description = "The address deploy-rs connects to over SSH. The default is the host name, which Tailscale MagicDNS resolves.";
            };
          };
        }
      )
    );
  };

  config.flake.nixosConfigurations = lib.mapAttrs (
    _name: host: inputs.nixpkgs.lib.nixosSystem { modules = [ host.module ]; }
  ) config.hosts;
}
