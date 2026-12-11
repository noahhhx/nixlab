{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  # The bundle every server imports.
  flake.modules.nixos.server = {
    imports = [
      nixos.base
      nixos.users
      nixos.secrets
      nixos.disko
      nixos.ssh
      nixos.tailscale
    ];
  };
}
