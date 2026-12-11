{ inputs, ... }:
{
  # Hosts declare their disk layout in disko.devices. nixos-anywhere applies
  # it at install time, and the same declaration generates fileSystems.
  flake.modules.nixos.disko = {
    imports = [ inputs.disko.nixosModules.disko ];
  };
}
