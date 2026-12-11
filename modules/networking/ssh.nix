{
  flake.modules.nixos.ssh = {
    # Port 22 stays open on every interface so nixos-anywhere can install over
    # the LAN. Restrict it to tailscale0 once every host is on the tailnet.
    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "prohibit-password";
      };
    };
  };
}
