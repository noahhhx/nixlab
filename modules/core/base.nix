{ inputs, lib, ... }:
{
  flake.modules.nixos.base = {
    boot.loader.systemd-boot.enable = lib.mkDefault true;
    boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

    nix.settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = true;
    };

    nix.gc = {
      automatic = true;
      dates = "weekly";
      persistent = true;
      options = "--delete-older-than 14d";
    };

    nix.registry.nixpkgs.flake = inputs.nixpkgs;
    nix.nixPath = [ "nixpkgs=flake:nixpkgs" ];

    networking.firewall.enable = true;

    time.timeZone = "Europe/London";
  };

  vmTests.base = ''
    machine.wait_for_unit("firewall.service")
    machine.succeed("grep -q flakes /etc/nix/nix.conf")
  '';
}
