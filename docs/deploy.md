# Deploy a change

Push a change in this repo to one host or to every host with deploy-rs.

Run every command from the repo root in the dev shell (`nix develop`).

1. Verify the change:

   ```sh
   git add -A
   ./scripts/verify.sh all
   ```

2. Deploy it.

   - To deploy to every host, run `deploy .`.
   - To deploy to one host, run `deploy .#<host>`.
   - To see what would change first, add `--dry-activate`.

3. Commit the change.

## What deploy-rs does

deploy-rs builds each system on the laptop and copies it to the host over SSH as `root`. It then activates the new system and waits for the laptop to reach the host again. If the laptop cannot reach the host, deploy-rs rolls the host back to its previous system.

## When a deploy fails

- If the build fails, run `./scripts/verify.sh build`. The error is in your change, not on the host.
- If the host rolled back, the change broke SSH or networking. Read the activation log in the deploy output, fix the change, and deploy again.
- If the connection fails before the copy, check that the host is on the tailnet with `tailscale status`. To override the address, see [Use a different deploy address](add-a-host.md#use-a-different-deploy-address).
