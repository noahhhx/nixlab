# Secrets

This repo is public, and so is every old commit. Sensitive values go in sops or stay out.

## Where each value goes

| Value | Where |
|---|---|
| Credentials: passwords, API keys, tokens, private keys | A sops file under `secrets/` |
| Private facts: IP addresses, the tailnet domain, email addresses | Nowhere. Use the MagicDNS name, or sops if a service needs the value |
| Public values: public keys, host names, the public domain | Nix code |

Never put the first two in Nix code. Every user on the host can read the Nix store.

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

`scripts/check-secrets.sh` fails on:

- Anything that gitleaks finds. `.gitleaks.toml` adds rules for IPv4 addresses, email addresses, `.ts.net` names, and credential files.
- A `gitleaks:allow` marker that hides a finding.
- A file under `secrets/` that sops has not encrypted.

| Where it runs | What it scans |
|---|---|
| The pre-commit hook, which `nix develop` turns on | The staged changes |
| `./scripts/verify.sh` | Every commit, the index, and the work tree |
| GitHub Actions, on each push to `main` and each pull request | Every commit |

GitHub push protection also rejects known token formats.

## When the check flags a line

- If the value is sensitive, move it to sops or replace it with a host name.
- If the value is not sensitive, such as a documentation address, change it to a reserved example. Use an address in `192.0.2.0/24` or an `@example.com` email. The config allows both.
- If neither works, ask the owner. A `gitleaks:allow` marker does not help, because `scripts/check-secrets.sh` rescans the line without it.

## If a sensitive value reaches GitHub

Treat the value as public, because GitHub keeps commits and forks after a rewrite.

1. Rotate the credential first. For a private fact, decide whether it needs to change.
2. Remove the value from the code, and move it to sops.
3. If you also want it out of the history, rewrite the history with `git filter-repo` and force-push. Rotation is still required.
