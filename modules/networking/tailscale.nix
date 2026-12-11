{
  flake.modules.nixos.tailscale = {
    # Join the tailnet by hand once after install: sudo tailscale up
    services.tailscale = {
      enable = true;
      openFirewall = true;
    };

    networking.firewall.trustedInterfaces = [ "tailscale0" ];
  };

  vmTests.tailscale = ''
    machine.wait_for_unit("tailscaled.service")
  '';
}
