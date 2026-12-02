# Upgrade cs16 to ReHLDS: trial on a test port, then switch (issue #14, spec #10)

Runs the upgraded `cs16` image ([ADR 0006](../adr/0006-upgrade-cs16-to-rehlds-stack.md)) as `cs16-test` on UDP 27016, next to the live `cs16` on 27015, checks it, then switches `cs16`. Players on 27015 notice nothing until step 6. RCON commands: client console, after `rcon_password "<RCON_PASSWORD>"` ([Deploy an App](deploy-app.md)). Server commands: `ssh raszio@fun-gru1.davi.dev.br`.

Laptop: `export AWS_PROFILE=<fun account profile>`. Never commit IPs or security group IDs: this repo is public.

## 1. Prepare

1. Ask the friends which non-Steam client they use (protocol 47 or 48, which emulator). SmartSteamEmu3 won't join under Reunion: tell them before the trial.
2. Check out the upgrade branch, clean: `git status` shows nothing to commit.
3. The Reunion salt is set: `grep -c '^REUNION_SALT=' servers/fun-gru1/apps/cs16/secrets.sops.env` → `1` (keys stay readable, values encrypted). If not: `sops servers/fun-gru1/apps/cs16/secrets.sops.env`, add `REUNION_SALT=<output of openssl rand -hex 32>`, save, commit. Deploy refuses without it. Never change it after the switch: every non-Steam ID would change again.
4. Start the Server with the n8n form; `make status HOST=fun-gru1` → `running`, `DNS ok`.
5. Server: `ls /opt/fun-servers/apps/` has no `cs16-test` (left over: step 7 first).

## 2. Open UDP 27016 (temporary, closed in step 7)

```sh
sg=$(aws ec2 describe-instances --region sa-east-1 --filters Name=tag:Name,Values=cs16 Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].SecurityGroups[?GroupName==`cs16`].GroupId' --output text)
aws ec2 authorize-security-group-ingress --region sa-east-1 --group-id "$sg" --protocol udp --port 27016 --cidr 0.0.0.0/0
```
Don't add it to `firewall:` in `servers/fun-gru1/server.yml`: it is gone after the trial.

## 3. Copy the stats (copy, never move)

Server, before the first test deploy (a non-empty `state/` also stops deploy restoring an old `cs16-test` backup):
```sh
mkdir /opt/fun-servers/apps/cs16-test       # as raszio: deploy rsyncs into it
sudo install -d -o 1000 -g 1000 -m 0700 /opt/fun-servers/apps/cs16-test/state
sudo cp -p /opt/fun-servers/apps/cs16/state/csstats.dat /opt/fun-servers/apps/cs16-test/state/
sudo ls -l /opt/fun-servers/apps/cs16/state/csstats.dat /opt/fun-servers/apps/cs16-test/state/csstats.dat   # same size, both there
```

## 4. Deploy the test

1. Laptop, on the upgrade branch: `make deploy HOST=fun-gru1 APP=cs16 DEPLOY_ARGS="--name cs16-test --port 27016"`
2. `make status HOST=fun-gru1` lists `cs16-test-hlds-1` `Up` next to `cs16-hlds-1`.
3. Game console: `connect fun-gru1.davi.dev.br:27016`.

A fix to the image: commit, repeat step 4.1 (state stays).

## 5. Checklist (all on 27016)

1. Versions: `rcon meta list` → Reunion, AMX Mod X, PODBot (or YaPB) all `RUN`. `rcon amxx version` → the pinned 1.10 build. `rcon version` → ReHLDS.
2. Steam: the Operator joins with Steam. `rcon status` shows a real `STEAM_0:X:Y`.
3. Non-Steam: a friend joins with each client from step 1.1 (protocol 48, and 47 if used). `rcon status` twice, with a reconnect between: the same ID both times.
4. AMX admin: with `setinfo _pw "<AMX_ADMIN_PASSWORD>"`, `amxmodmenu` opens, kick a bot from it, `amx_map de_dust2` changes map. Then `setinfo _pw ""`, `retry`: `amxmodmenu` → no access.
5. Stats:
   1. `say /top15` → lists existing Steam players. `say /rank` → a rank. Round end → `statsx` HUD.
   2. `rcon changelevel de_dust2`.
   3. Server: `sudo ls -l /opt/fun-servers/apps/cs16-test/state/csstats.dat` → mtime is now.
   4. Server: `cd /opt/fun-servers/apps/cs16-test && docker compose -p cs16-test restart`.
   5. Rejoin, `say /top15` → same players.
6. Map vote: `rcon mp_timelimit 3` → the `mapchooser` vote comes up before the end. `amx_votemap de_inferno` starts a vote. `amx_mapmenu` lists `maps.ini`. `say nextmap` and `say timeleft` answer correctly.
7. Bots: `rcon pb add` (YaPB: `rcon yb add`) a few times, both teams. Bots buy, follow waypoints, plant and defuse. Three `rcon changelevel <map>`: no crash (`make status HOST=fun-gru1`, `docker logs cs16-test-hlds-1`).
8. Fastdl: delete `cstrike_downloads/maps/35hp_2.bsp` from a client, `rcon changelevel 35hp_2`, join: it downloads fast, over HTTP from `sv_downloadurl`.
9. Bans: `rcon banid 0 <unused STEAM_0:X:Y>`, `rcon writeid`; `rcon addip 0 <unused IP>`, `rcon writeip`. Server: `sudo cat /opt/fun-servers/apps/cs16-test/state/banned.cfg /opt/fun-servers/apps/cs16-test/state/listip.cfg` shows both. Undo: `rcon removeid <same ID>`, `rcon removeip <unused IP>`, `rcon writeid`, `rcon writeip`.
10. Memory: Server, `docker stats --no-stream cs16-test-hlds-1` with bots in → well under the 384 MiB limit.

**PODBot fails check 1 or 7** (not `RUN`, bots don't buy/move/plant, crash on changelevel):
1. `gh issue create -R raszio/fun-servers -t "cs16: swap PODBot for YaPB 4.4.957 (ADR 0006)" -b "PODBot failed check 5.<n> of the upgrade trial (#14): <what happened>"`
2. Stop here. Leave `cs16-test` up; the live `cs16` is untouched. Resume at step 4.1 once that issue is merged.

**AMX Mod X 1.10 fails a check**:
1. `gh issue create -R raszio/fun-servers -t "cs16: pin AMX Mod X 1.9.0.5303 (ADR 0006)" -b "AMX Mod X 1.10 failed check 5.<n> of the upgrade trial (#14): <what happened>"`
2. Stop here, as above. Resume at step 4.1, full checklist.

## 6. Switch cs16 on 27015

1. Tell the friends (a few hours ahead):
   > The CS server gets an engine upgrade on <date/time>, a minute of downtime. If you play without Steam: your stats rank starts from zero, once, and old bans by ID don't carry over. Steam players keep everything.
2. Server: `sudo fun-app-state backup` (fresh copy of the live stats and bans).
3. Laptop: `git log -1 --format=%h main` → note it: the rollback point. Merge the upgrade branch into `main` and check it out.
4. `make deploy HOST=fun-gru1 APP=cs16`. The image changed: the container is recreated, players dropped ~20 s.
5. Check: `make status HOST=fun-gru1` → `cs16-hlds-1` `Up`; join `cs.davi.dev.br`; `rcon meta list` all `RUN`; `say /top15` lists the old stats.

Rollback: `git revert` the upgrade commits on `main` (back to step 6.3's commit), then `make deploy HOST=fun-gru1 APP=cs16`. State stays: the csstats format is the same in both stacks.

## 7. Remove the test (after step 6 is verified)

1. Server:
   ```sh
   cd /opt/fun-servers/apps/cs16-test && docker compose -p cs16-test down --rmi local
   sudo rm -rf /opt/fun-servers/apps/cs16-test
   ```
2. Laptop (only after 7.1, else the next backup uploads it again): `aws s3 rm --recursive s3://fun-backups-sa-east-1/fun-gru1/cs16-test/`. Versions expire in 30 days.
3. Laptop: close UDP 27016 (`sg=` as in step 2):
   ```sh
   aws ec2 revoke-security-group-ingress --region sa-east-1 --group-id "$sg" --protocol udp --port 27016 --cidr 0.0.0.0/0
   aws ec2 describe-security-groups --region sa-east-1 --group-ids "$sg" \
     --query 'SecurityGroups[].IpPermissions[].[IpProtocol,FromPort,length(IpRanges)]' --output text
   ```
   Expected left: `udp 27015 1` and the SSH rule(s).
