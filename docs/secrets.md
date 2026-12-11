# Keep sensitive values out of the public repo

This repo is public. Anything committed is readable by anyone, including in old commits. This page says where each kind of sensitive value goes and how the repo blocks a leak.

## Where each value goes

- **Credentials**, such as passwords, API keys, tokens, and private keys, go in a sops-encrypted file under `secrets/`. A host reads them at runtime through sops-nix.
- **Private facts about the network**, such as the home public IP, LAN and Tailscale addresses, the tailnet domain, and email addresses, stay out of the repo. Refer to a host by its MagicDNS name, such as `nas`. If a service needs the literal value, store it in sops like a credential.
- **Public values**, such as SSH public keys, age public keys, the public domain, and host names, can go in Nix code.

Never put a credential or a private fact in Nix code, even in a variable. The Nix store is readable by every user on the host, and the value ends up in git.

## Add a secret

The examples use a file named `secrets/app.yaml`, a key named `api-token`, and the host `mini1`.

1. Make sure `.sops.yaml` lists the host's age key in the creation rule for the file. [add-a-host.md](add-a-host.md) shows how to get the key.

2. Create or edit the file. `sops` opens a decrypted copy in your editor and encrypts it when you save:

   ```sh
   sops secrets/app.yaml
   ```

   Write plain YAML, such as `api-token: <value>`.

3. Declare the secret in the module that uses it:

   ```nix
   sops.secrets.api-token = {
   	sopsFile = ../../secrets/app.yaml;
   	owner = "app";
   };
   ```

   The path is relative to the module file. On the host, the decrypted value is in the file at `config.sops.secrets.api-token.path`, which is under `/run/secrets/`.

4. Pass the path to the service. Most services take a file option, such as `passwordFile` or `environmentFile`. If a service needs the value inside a config file, build the file with `sops.templates`:

   ```nix
   sops.templates."app.env".content = ''
   	API_TOKEN=${config.sops.placeholder.api-token}
   '';
   ```

   The rendered file is at `config.sops.templates."app.env".path`.

5. Commit `secrets/app.yaml` and the module. The file is encrypted, so it is safe in git.

To read or change a secret later, run `sops secrets/app.yaml` again. After you add a host or an admin to `.sops.yaml`, re-encrypt every file for the new key list with `sops updatekeys secrets/<file>.yaml`.

## How the repo blocks a leak

`scripts/check-secrets.sh` runs two checks:

- gitleaks, configured by `.gitleaks.toml`, with the default gitleaks rules for credentials. The config adds rules for IPv4 addresses, email addresses, `.ts.net` names, and credential file names such as `.env` and `*.pem`.
- A check that no `gitleaks:allow` marker hides a finding.
- A check that every file under `secrets/` is a `.yaml` file that sops has encrypted.

`scripts/test-checks.sh` plants a leak of each kind and proves that the scan catches it.

The checks run in three places:

| Where | What it scans | How it starts |
|---|---|---|
| The pre-commit hook in `.githooks/pre-commit` | The staged changes | `nix develop` sets `core.hooksPath` to `.githooks` |
| The `secrets` tier of `./scripts/verify.sh` | Every commit, the index, and the work tree | Runs by default |
| The `verify` GitHub Actions workflow | Every commit | Every push to `main` and every pull request |

GitHub secret scanning with push protection is also on for the repo. It rejects a push that contains a known token format.

## When the check flags a line

- If the value is sensitive, move it to sops or replace it with a host name.
- If the value is not sensitive, such as a documentation address, change it to a reserved example. Use an address in `192.0.2.0/24` or an `@example.com` email. The config allows both.
- If neither works, ask the owner. A `gitleaks:allow` marker does not help, because `scripts/check-secrets.sh` rescans the line without it.

## If a sensitive value reaches GitHub

Treat the value as public, because GitHub keeps commits and forks after a rewrite.

1. Rotate the credential first. For a private fact, decide whether it needs to change.
2. Remove the value from the code, and move it to sops.
3. If you also want it out of the history, rewrite the history with `git filter-repo` and force-push. Rotation is still required.
