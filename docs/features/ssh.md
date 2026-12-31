# SSH

Key-only OpenSSH on every server. The module is `modules/networking/ssh.nix`.

## Why

- deploy-rs and nixos-anywhere work over SSH as `root`.
- sops-nix derives each host's age key from the SSH host key.
- It works on the LAN, before a machine has joined the tailnet.

## What the module sets

| Setting | Effect |
|---|---|
| `services.openssh.enable = true` | Runs `sshd` on port 22, open on every interface. |
| `settings.PasswordAuthentication = false` | Refuses passwords. |
| `settings.KbdInteractiveAuthentication = false` | Refuses keyboard-interactive logins. |
| `settings.PermitRootLogin = "prohibit-password"` | Lets `root` log in with a key only. |

## What the module does not set

- **Authorized keys.** `adminKeys` in `modules/core/users.nix` lists them, for `noah` and `root`.
- **Host keys.** NixOS generates them at first boot, so a reinstall makes new ones.

## What depends on it

- [Deploys](../deploy.md) and [installs](../add-a-host.md).
- [Secrets](../secrets.md). A new host key means a new age key in `.sops.yaml`.

## Common tasks

- **Let another machine log in.** Add its public key to `adminKeys`.
- **After a reinstall.** Remove the old host key with `ssh-keygen -R <name>`. Get the new age key with `ssh-keyscan -t ed25519 <name> | ssh-to-age`, replace the old one in `.sops.yaml`, and run `sops updatekeys` on each file that the host decrypts.
- **Get console access.** Set a password on the host with `passwd`. SSH still refuses it.
