# Deploy an App

`scripts/deploy.sh` pushes `servers/<server>/apps/<app>/` as committed (HEAD) to the Server and runs `docker compose up` there (ADR 0001). It refuses if the instance isn't running or DNS doesn't point at it. Example: `cs16` on `fun-gru1`.

1. Laptop has AWS credentials for the fun account: `aws sts get-caller-identity`.
2. Start the Server with the n8n form. `make status HOST=fun-gru1` must show `running` and `DNS ok`.
   While `fun-gru1.davi.dev.br` isn't set up yet, add `SSH_HOST=cs.davi.dev.br` to every `make` below. Never use `fun-gru1.davi.dev.br` before then: it resolves to an unrelated host via a wildcard.
3. Commit your change (uncommitted edits are not deployed).
4. `make deploy HOST=fun-gru1 APP=cs16`
   Side by side with the legacy server, on a test port: `DEPLOY_ARGS="--name cs16-test --port 27016"`.
5. Check: `make status HOST=fun-gru1` lists the container `Up`; join `<dns name>:<port>` from the game.
6. Rollback: `git revert <commit>`, then step 4 again.

**Secrets** (`servers/<server>/apps/<app>/secrets.sops.env`): edit with `sops <file>`, commit, deploy. A value left as `REPLACE_ME` drops the line that uses it (the deploy warns). cs16 has:
- `RCON_PASSWORD`: RCON (`rcon_password "<value>"` in the client console, then `rcon status`).
- `AMX_ADMIN_PASSWORD`: AMX admin password; put `setinfo _pw "<value>"` in your client's `autoexec.cfg`.
- `ADMIN_STEAMID`: the Operator's SteamID (`STEAM_0:X:Y`, shown by `status` in the console). Starts as `REPLACE_ME`: no AMX admin until set.

**Content** (maps, sounds): from the assets bucket, synced by the deploy. Adding a map: [App content](app-content.md). The first deploy of an App with content pushes all of it from the laptop (cs16: ~2.5 GB); later deploys send only changes.

**Stop the Server**: `make stop HOST=fun-gru1` (asks first). Starting is always the n8n form.

**No AWS credentials** (testing only): `SKIP_AWS_CHECK=1 make deploy ...` skips the instance and DNS checks with a loud warning. Check the SSH host by hand first.

If SSH stops working: [Break-glass access](break-glass.md).
