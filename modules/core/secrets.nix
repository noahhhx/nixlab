{ inputs, ... }:
{
  flake.modules.nixos.secrets = {
    imports = [ inputs.sops-nix.nixosModules.sops ];

    # Each host decrypts with an age key derived from its SSH host key.
    # .sops.yaml lists the matching public keys.
    sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
  };
}
