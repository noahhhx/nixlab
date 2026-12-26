# Add a host

Install NixOS on a new machine from this repo with nixos-anywhere, then deploy it with deploy-rs.

> [!WARNING]
> nixos-anywhere erases **every disk** that the host's disko declaration names, not one. On a host with several disks, such as the [nas](hosts/nas.md), that includes the disks that hold data and backups. The default command always erases. To reinstall a host and keep a disk, follow [the reinstall section in hosts/nas.md](hosts/nas.md#reinstall-and-keep-the-hdd) and do not run step 4 as it is written here.

## Before you start

- The machine runs any Linux that you can reach over SSH as root with your key. The NixOS installer ISO works. After it boots, set a root password with `passwd`, then copy your key with `ssh-copy-id root@<ip>`.
- You know the target disk, and every other disk that the host's declaration names. To list the disks, run `lsblk` on the machine. Use a `/dev/disk/by-id/...` path, because `/dev/sda` and `/dev/nvme0n1` can change between boots. Take the `wwn-...` name where the disk has one. The `ata-...` and `nvme-...` names carry the drive's serial number, and this repo is public. If a disk has no `wwn-` name, use its `/dev/disk/by-path/...` name, or decide that the serial number may be public.
- You are in the dev shell (`nix develop`).

## Steps

The examples use the host name `mini1`. Replace it with your host name. For a host with several disks and btrfs subvolumes, see [hosts/nas.md](hosts/nas.md).

1. Create `modules/hosts/mini1.nix`:

   ```nix
   {
   	hosts.mini1.module = {
   		imports = [ ./_facts/mini1.nix ];

   		disko.devices.disk.main = {
   			device = "/dev/disk/by-id/<your-disk>";
   			type = "disk";
   			content = {
   				type = "gpt";
   				partitions = {
   					ESP = {
   						size = "1G";
   						type = "EF00";
   						content = {
   							type = "filesystem";
   							format = "vfat";
   							mountpoint = "/boot";
   							mountOptions = [ "umask=0077" ];
   						};
   					};
   					root = {
   						size = "100%";
   						content = {
   							type = "filesystem";
   							format = "ext4";
   							mountpoint = "/";
   						};
   					};
   				};
   			};
   		};

   		networking.hostName = "mini1";
   		nixpkgs.hostPlatform = "x86_64-linux";
   		system.stateVersion = "26.05";
   	};
   }
   ```

2. Create the placeholder `modules/hosts/_facts/mini1.nix`, which contains `{ }`. nixos-anywhere replaces it at install time.

3. Stage the files and verify them:

   ```sh
   git add -A
   ./scripts/verify.sh fmt eval build
   ```

4. Install. The machine reboots into NixOS at the end:

   ```sh
   nixos-anywhere \
   	--flake .#mini1 \
   	--generate-hardware-config nixos-generate-config modules/hosts/_facts/mini1.nix \
   	--target-host root@<ip>
   ```

   The command writes the machine's hardware facts to `modules/hosts/_facts/mini1.nix`.

5. Remove the installer's old host key from `~/.ssh/known_hosts`, because the installed system has a new one:

   ```sh
   ssh-keygen -R <ip>
   ```

6. Join the tailnet. Log in to the machine:

   ```sh
   ssh noah@<ip>
   ```

   Run `sudo tailscale up` and open the URL that it prints. In the Tailscale admin console, disable key expiry for the machine.

7. Add the host's age key to `.sops.yaml`, so that the host can decrypt secrets. To get the key, run:

   ```sh
   ssh-keyscan -t ed25519 mini1 | ssh-to-age
   ```

   Add it under `keys` as `&host_mini1`, then add `*host_mini1` to each creation rule whose secrets the host needs. If an encrypted file already exists, run `sops updatekeys secrets/<file>.yaml`.

8. Check that deploy-rs reaches the host over Tailscale:

   ```sh
   deploy .#mini1
   ```

9. Commit the host file, the facts file, and `.sops.yaml`.

## Use a different deploy address

If MagicDNS does not resolve the host name, add a `Host` alias for the machine to `~/.ssh/config` on your laptop. The address then stays out of the repo. Point deploy-rs at the alias in the host file:

```nix
hosts.mini1.deploy.hostname = "mini1-lan";
```
