# Deploy a change

Run these from the repo root in the dev shell (`nix develop`).

1. Verify the change:

   ```sh
   git add -A
   ./scripts/verify.sh all
   ```

2. Deploy to one host with `deploy .#<host>`, or to all with `deploy .`. Add `--dry-activate` to see what would change.

3. Commit the change.

deploy-rs builds on the laptop, copies the system over SSH as `root`, and activates it. If the laptop cannot reach the host afterwards, the host rolls back.

## When a deploy fails

- **The build fails.** The error is in the change, not on the host. Run `./scripts/verify.sh build`.
- **The host rolled back.** Activation failed, or the change broke SSH or networking. Read the activation log in the deploy output.
- **The connection fails.** Check the host with `tailscale status`, or [use a different address](add-a-host.md#use-a-different-deploy-address).
