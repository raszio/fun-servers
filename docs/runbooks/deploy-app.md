# Deploy an App

`scripts/deploy.sh` pushes `servers/<server>/apps/<app>/` as committed (HEAD) to the Server and runs `docker compose up` there (ADR 0001). It refuses if the instance isn't running or DNS doesn't point at it. Example: `cs16` on `fun-gru1`.

1. Laptop has AWS credentials for the fun account: `aws sts get-caller-identity`.
2. Start the Server with the n8n form. `make status HOST=fun-gru1` must show `running` and `DNS ok` (`fun-gru1.davi.dev.br`, the Server's own record).
   `DNS stale` right after a start: wait a minute (TTL 60) and retry. Still stale: the n8n form didn't update the record; never override the host to get past it.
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

**App state** (cs16: bans `banned.cfg`/`listip.cfg`, `csstats.dat`, `vault.ini`): every file compose mounts from `./state/` lives in `<apps dir>/<app>/state/` on the Server, never in git (bans hold player IPs). Deploys never overwrite it. It is uploaded to `s3://fun-backups-sa-east-1/<server>/<app>/state/` when the Server shuts down and daily (`fun-app-state backup`, Ansible role `app_state`).
- Back up now: `ssh raszio@<dns name> sudo fun-app-state backup`.
- Rebuilt Server: just deploy. An empty `state/` is restored from the latest backup before the container starts.
- Roll back to an older backup (versions kept 30 days): `aws s3api list-object-versions --bucket fun-backups-sa-east-1 --prefix <server>/<app>/state/`, download the version you want (`aws s3api get-object --version-id ...`), copy it over the file in `state/` on the Server, then `docker compose -p <app> restart` in the App folder.
- Bans only reach `banned.cfg`/`listip.cfg` when written: after `banid`/`addip`, run `writeid`/`writeip` (RCON).
- First-time AWS setup (once, re-runnable): `scripts/aws-backups-bucket-setup.sh`, then `scripts/aws-server-role-setup.sh <server>`, then `make provision HOST=<server>`.

**Stop the Server**: `make stop HOST=fun-gru1` (asks first). Starting is always the n8n form.

**No AWS credentials** (testing only): `SKIP_AWS_CHECK=1 make deploy ...` skips the instance and DNS checks with a loud warning. Check the SSH host by hand first.

If SSH stops working: [Break-glass access](break-glass.md).
