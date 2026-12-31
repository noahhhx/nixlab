{
  flake.modules.nixos.ssh = {
    # Port 22 stays open on every interface so nixos-anywhere can install over
    # the LAN.
    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "prohibit-password";
      };
    };
  };

  vmTests.ssh = ''
    machine.wait_for_unit("sshd.service")
    sshd = machine.succeed("sshd -T").lower()
    assert "passwordauthentication no" in sshd, sshd
    assert "kbdinteractiveauthentication no" in sshd, sshd
    assert "permitrootlogin prohibit-password" in sshd or "permitrootlogin without-password" in sshd, sshd
  '';
}
