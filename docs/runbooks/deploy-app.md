# Deploy an App

`scripts/deploy.sh` pushes `servers/<server>/apps/<app>/` as committed (HEAD) to the Server and runs `docker compose up` there (ADR 0001). It refuses if the instance isn't running or DNS doesn't point at it. Example: `cs16` on `fun-gru1`.

1. Laptop has AWS credentials for the fun account: `aws sts get-caller-identity`.
2. Start the Server with the n8n form. `make status HOST=fun-gru1` must show `running` and `DNS ok` (`fun-gru1.davi.dev.br`, the Server's own record).
   `DNS stale` right after a start: wait a minute (TTL 60) and retry. Still stale: the n8n form didn't update the record; never override the name (`SSH_NAME=...`) to get past it. `SSH_NAME` is only for a Server whose own record doesn't exist yet or is broken (break-glass).
3. Commit your change (uncommitted edits are not deployed).
4. `make deploy HOST=fun-gru1 APP=cs16`
   Side by side with the running App, on a test port: `DEPLOY_ARGS="--name cs16-test --port 27016"`.
   A deploy recreates the container (players are dropped, ~20 s) only when something it runs changed: the image, `compose.yml`, or a rendered file (`rendered/`, from secrets and `*.template`). The deploy prints `rendered/ changed since the last deploy: recreating the containers` in that last case. Content changes never recreate it: `content/` is a directory mount, and `changelevel` picks new files up.
5. Check: `make status HOST=fun-gru1` lists the container `Up`; join `<dns name>:<port>` from the game.
6. Rollback: `git revert <commit>`, then step 4 again.

**Secrets** (`servers/<server>/apps/<app>/secrets.sops.env`): edit with `sops <file>`, commit, deploy. A value left as `REPLACE_ME` drops the line that uses it (the deploy warns), except where a template marks it required (`${KEY:?}`): then the deploy refuses. cs16 has:
- `RCON_PASSWORD`: RCON (`rcon_password "<value>"` in the client console, then `rcon status`).
- `AMX_ADMIN_PASSWORD`: AMX admin password; put `setinfo _pw "<value>"` in your client's `autoexec.cfg`.
- `ADMIN_STEAMID`: the Operator's SteamID (`STEAM_0:X:Y`, shown by `status` in the console). Starts as `REPLACE_ME`: no AMX admin until set.
- `ADMIN2_STEAMID`…`ADMIN6_STEAMID`, `ADMIN2_PASSWORD`…`ADMIN6_PASSWORD`: friend admins (no immunity, cfg, sv_password or rcon). Each one's line stays out of `users.ini` while their password is `REPLACE_ME`; they put `setinfo _pw "<their password>"` in their `autoexec.cfg`.
- `REUNION_SALT`: Reunion's `SteamIdHashSalt` (`reunion.cfg`): non-Steam players' IDs are hashed with it. Required: the deploy refuses while it is missing or `REPLACE_ME`. Set once to the output of `openssl rand -hex 32`; never change it after players have joined, or every non-Steam ID (stats, bans by ID) changes.

**Rendered files and ownership.** `rendered/` (dir 0700, files 0600) and `state/` on the Server are owned by uid 1000, the image's `steam` user, so the container can read them and nobody else can. On the Amazon Linux host uid 1000 is `ec2-user`, the break-glass user that EC2 Instance Connect logs in as ([Break-glass access](break-glass.md)), so `ls -l` shows `ec2-user` as owner. That is acceptable: `ec2-user` has no SSH key of its own (`ssh_locked_users`), only Instance Connect's short-lived key, and anyone who gets in that way also has passwordless sudo, so they could read the files anyway. Don't "fix" it by chowning to `raszio` or root: the container would lose access. To read a secret on the Server use `sudo cat <apps dir>/<app>/rendered/<file>`. The hash of the last deployed `rendered/` is `<apps dir>/<app>/.rendered.sha256`. Deleting it is harmless: the next deploy then recreates only if a rendered file actually changed.

**Content** (maps, sounds): from the assets bucket, synced by the deploy. Adding a map: [App content](app-content.md). The first deploy of an App with content pushes all of it from the laptop (cs16: ~2.5 GB); later deploys send only changes.

**App state** (cs16: bans `banned.cfg`/`listip.cfg`, `csstats.dat`, `vault.ini`): every file compose mounts from `./state/` lives in `<apps dir>/<app>/state/` on the Server, never in git (bans hold player IPs). An App can also mount `./state` whole (a directory tree, e.g. a controller's database): restore and backup keep its subdirectories. Deploys never overwrite it. It is uploaded to `s3://fun-backups-sa-east-1/<server>/<app>/state/` when the Server shuts down and daily (`fun-app-state backup`, Ansible role `app_state`).
- Back up now: `ssh raszio@<dns name> sudo fun-app-state backup`.
- Rebuilt Server: just deploy. An empty `state/` is restored from the latest backup before the container starts.
- `fun-app-state` lives on the Server: after it changes (e.g. whole-directory state, issue #16), run `make provision HOST=<server>` before deploying an App that needs it.
- Roll back to an older backup (versions kept 30 days): `aws s3api list-object-versions --bucket fun-backups-sa-east-1 --prefix <server>/<app>/state/`, download the version you want (`aws s3api get-object --version-id ...`), copy it over the file in `state/` on the Server, then `docker compose -p <app> restart` in the App folder.
- Bans only reach `banned.cfg`/`listip.cfg` when written: after `banid`/`addip`, run `writeid`/`writeip` (RCON).
- Only the host reaches the backups bucket: the instance role's credentials come from instance metadata, which is IMDSv2-only with hop limit 1 (`scripts/aws-server-role-setup.sh` enforces it), so containers can't get them. A container that needs AWS access would need its own credentials. Don't raise the hop limit to give it the instance role.
- First-time AWS setup (once, re-runnable): `scripts/aws-backups-bucket-setup.sh`, then `scripts/aws-server-role-setup.sh <server>`, then `make provision HOST=<server>`.

**Stop the Server**: `make stop HOST=fun-gru1` (asks first). Starting is always the n8n form.

**No AWS credentials** (testing only): `SKIP_AWS_CHECK=1 make deploy ...` skips the instance and DNS checks with a loud warning. Check the SSH host by hand first.

If SSH stops working: [Break-glass access](break-glass.md).
