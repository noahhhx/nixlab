# SSH

Every server runs OpenSSH. I log in, install, and deploy over it. The `ssh` feature lives in `modules/networking/ssh.nix`. The `server` bundle imports it, so every host gets it.

## Why the servers use OpenSSH

- **deploy-rs and nixos-anywhere need it.** Both tools copy a system to the host and run commands there over SSH as `root`.
- **The host key decrypts secrets.** sops-nix derives each host's age key from `/etc/ssh/ssh_host_ed25519_key`. No extra key has to be copied to a host. See [secrets.md](../secrets.md).
- **It works without the tailnet.** nixos-anywhere installs a machine before it has joined the tailnet, so the first login goes over the LAN. Tailscale SSH could not do that.

## What the module sets

| Setting | Effect |
|---|---|
| `services.openssh.enable = true` | Runs `sshd` on port 22. The default `services.openssh.openFirewall = true` opens port 22 on every interface. |
| `settings.PasswordAuthentication = false` | Refuses password logins. |
| `settings.KbdInteractiveAuthentication = false` | Refuses keyboard-interactive logins, which can also ask for a password. |
| `settings.PermitRootLogin = "prohibit-password"` | Lets `root` log in with a key only. deploy-rs logs in as `root`. |

The `users` feature in `modules/core/users.nix` adds the keys that may log in. It lists them in `adminKeys` and gives them to `noah` and to `root`. To let another machine log in, add its public key to `adminKeys`.

## What the module does not set

- **No port change.** `sshd` listens on port 22.
- **No restriction to `tailscale0`.** Port 22 stays open on the LAN so that nixos-anywhere can install over it. The plan is to restrict port 22 to `tailscale0` once every host is on the tailnet.
- **No pinned host keys.** NixOS generates an RSA key and an ed25519 key on first boot. A reinstall makes new ones.

## What depends on SSH

- **deploy-rs.** It connects as `root` to `hosts.<name>.deploy.hostname`. See [deploy.md](../deploy.md).
- **nixos-anywhere.** It installs over SSH as `root`. See [add-a-host.md](../add-a-host.md).
- **sops-nix.** The ed25519 host key decrypts the host's secrets. A new host key means a new age key, so `.sops.yaml` must list the new one.
- **The VM test.** `vm-test-server` in `modules/verification.nix` checks that `sshd` refuses passwords, that `root` logs in by key only, and that `noah` and `root` have an ed25519 key in `authorized_keys.d`.

## Common tasks

- To install a new host, follow [add-a-host.md](../add-a-host.md).
- After a reinstall, remove the old host key from your laptop with `ssh-keygen -R <name>`. Then get the new age key with `ssh-keyscan -t ed25519 <name> | ssh-to-age`, replace the old key in `.sops.yaml`, and run `sops updatekeys` on each file the host decrypts.
- For console access, set a password on the host with `passwd`. SSH still refuses it.
