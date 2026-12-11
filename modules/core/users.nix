let
  # Public keys only. The private keys never leave the machines that own them.
  adminKeys = [
    # My key on the Framework laptop
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOdVA0ag7LQZYl8G6KTalXCTw3NqkWcuC+H4leugfobx"
  ];
in
{
  flake.modules.nixos.users = {
    # Users have no passwords. Login is by SSH key only, so sudo cannot ask for one.
    # For console access, set a password on the host with passwd.
    security.sudo.wheelNeedsPassword = false;

    users.users.noah = {
      isNormalUser = true;
      description = "Noah";
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = adminKeys;
    };

    # deploy-rs connects as root.
    users.users.root.openssh.authorizedKeys.keys = adminKeys;
  };

  vmTests.users = ''
    machine.succeed("grep -q ssh-ed25519 /etc/ssh/authorized_keys.d/root")
    machine.succeed("grep -q ssh-ed25519 /etc/ssh/authorized_keys.d/noah")
    machine.succeed("id -nG noah | grep -qw wheel")
    machine.succeed("su noah -c 'sudo -n true'")
  '';
}
