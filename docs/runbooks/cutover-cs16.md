# Cutover: cs.davi.dev.br to the repo-managed cs16 App (issue #7)

**Done 2026-12-02, about 50 s of downtime.** One-off, kept as a record and for the rollback and cleanup notes. Moved players from the hand-made legacy container `cs16_dedicated` (compose project `cs16`, dir `/home/ec2-user/cs16`) to the `cs16` App deployed from this repo, on the same port (UDP 27015). Downtime is the gap between stopping the old container and the new one answering.

Outcome: the legacy container was removed after a `docker commit` snapshot (`cs16-legacy:cutover`); the `cs16` App from this repo serves UDP 27015; `cs` is a CNAME to `fun-gru1` (DNS only) and the n8n start form updates `fun-gru1`; stop/start via n8n verified. In step 3 the original `sudo chown ... "$s"/*` failed: the glob expanded as `raszio`, who can't read the 0700 dir. Harmless (the files were already uid 1000); the line below is fixed.

Laptop: `export AWS_PROFILE=<fun account profile>`. Cloudflare zone `davi.dev.br`, every record **DNS only (grey cloud)**. Never commit IPs, instance or security group IDs: this repo is public.

## 1. The Server's own DNS name (done 2026-12-02)

`fun-gru1.davi.dev.br` didn't exist: the `*.davi.dev.br` wildcard sent it to an unrelated host, so deploys used `SSH_HOST=cs.davi.dev.br`.

1. Cloudflare: `A fun-gru1 -> <instance public IP>`, TTL 60, DNS only (IP: `make status HOST=fun-gru1`).
2. Check: `make status HOST=fun-gru1` (no `SSH_HOST`) says `DNS ok` and lists the containers. A resolver that cached the wildcard needs up to 5 minutes. The host key is the same as `cs.davi.dev.br`'s: compare `ssh-keygen -F cs.davi.dev.br -l` with `ssh-keyscan -t ed25519 <ip> | ssh-keygen -lf -` before accepting it.

## 2. Pre-stage content (done 2026-12-02)

The first deploy of `cs16` would push all App content (2.5 GB) from the laptop during the downtime. Instead it was fetched ahead of time on the Server from the public assets bucket into `/opt/fun-servers/apps/cs16/content/`, with each file's mtime set to the laptop cache's (`~/.cache/fun-servers/assets/`, filled by `aws s3 sync` exactly as deploy does), so the deploy's rsync sends nothing. Check: `rsync -rlt --delete --dry-run --stats ~/.cache/fun-servers/assets/fun-app-assets-sa-east-1/cs16/ raszio@fun-gru1.davi.dev.br:/opt/fun-servers/apps/cs16/content/` → `Number of regular files transferred: 0`. Nothing is streamed through `docker`, so no container log fills the disk ([App content](app-content.md)).

## 3. Switch the container (done 2026-12-02)

**Decide first: the legacy container must go.** It belongs to compose project `cs16`, the `cs16` App's project name. `scripts/deploy.sh` refuses while any container of that project, running or stopped, wasn't deployed from `/opt/fun-servers/apps/cs16` (otherwise `up --remove-orphans` would delete it unasked). So `docker stop` alone isn't enough: after stopping and copying state out, remove the container (not its image, its dir or its `steamcmd` volume). For a full-fidelity rollback, snapshot it first with `docker commit`.

Prepare (players still on the old server):
- `make status HOST=fun-gru1`: `DNS ok`; `git status` clean on the commit to deploy; the dry-run from step 2 shows 0 files.
- `sudo fun-app-state backup` works on the Server (`systemctl status fun-app-state-backup`).

Then, in one go (`ssh raszio@fun-gru1.davi.dev.br`), timing from the stop:
```sh
docker stop -t 30 cs16_dedicated                 # graceful: AMX writes csstats.dat / vault.ini on map end/shutdown
docker commit cs16_dedicated cs16-legacy:cutover # rollback snapshot (writable layer incl. stats)
s=/opt/fun-servers/apps/cs16/state; d=/home/steam/cstrike/cstrike
sudo install -d -o 1000 -g 1000 -m 0700 $s
for f in addons/amxmodx/data/csstats.dat addons/amxmodx/data/vault.ini banned.cfg listip.cfg; do
  docker cp cs16_dedicated:$d/$f - 2>/dev/null | sudo tar -x -C $s ${f##*/} 2>/dev/null || echo "no $f"
done
sudo sh -c "chown 1000:1000 $s/* && chmod 0644 $s/*"  # glob inside sudo: $s is 0700, unreadable to raszio
docker rm cs16_dedicated                         # no -v: keeps its volume; image and dir stay too
```
Laptop: `make deploy HOST=fun-gru1 APP=cs16` (name `cs16`, port 27015 by default). The deploy's `fun-app-state restore` leaves the copied files alone (state/ isn't empty) and creates the missing ban files empty.

Then remove the side-by-side test: `docker compose -p cs16-test down --rmi local` in `/opt/fun-servers/apps/cs16-test`, then `sudo rm -rf /opt/fun-servers/apps/cs16-test`. Its backups prefix (`fun-gru1/cs16-test/`) may stay.

Verify:
- Laptop: the server answers an A2S query on `cs.davi.dev.br:27015`; RCON `status` works.
- `docker logs cs16-hlds-1 | grep 'Loaded 1 admin'`; `rcon changelevel <custom map>`, and it loads.
- `sudo ls -la /opt/fun-servers/apps/cs16/state/` has `csstats.dat` with the old size or bigger.
- `sudo systemctl start fun-app-state-backup && aws s3 ls s3://fun-backups-sa-east-1/fun-gru1/cs16/state/`.

**Rollback** (if the new App doesn't come up within a few minutes): `docker compose -p cs16 down` in `/opt/fun-servers/apps/cs16`, then `docker run -d --name cs16_dedicated --restart unless-stopped -p 27015:27015/udp -p 27015:27015/tcp -v /home/ec2-user/cs16/server.cfg:/home/steam/cstrike/cstrike/server.cfg cs16-legacy:cutover` (same port, config and entrypoint as the old container, its stats inside).

## 4. Security group: UDP 27015 only (done 2026-12-02)

HLDS and RCON are UDP. The legacy compose also published TCP 27015; nothing listens there after the cutover. Re-runnable (finds the group by the instance's Name tag, never a hard-coded ID; `revoke` of an absent rule is reported and harmless):
```sh
sg=$(aws ec2 describe-instances --region sa-east-1 --filters Name=tag:Name,Values=cs16 Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].SecurityGroups[?GroupName==`cs16`].GroupId' --output text)
for p in tcp:27015 tcp:27016 udp:27016 tcp:27017 udp:27017; do
  aws ec2 revoke-security-group-ingress --region sa-east-1 --group-id "$sg" --protocol "${p%%:*}" --port "${p#*:}" --cidr 0.0.0.0/0 \
    --query Return --output text 2>&1 | sed "s/^/$p: /"
done
aws ec2 describe-security-groups --region sa-east-1 --group-ids "$sg" \
  --query 'SecurityGroups[].IpPermissions[].[IpProtocol,FromPort,length(IpRanges)]' --output text
```
Expected left: `udp 27015 1` and the SSH rule(s). Then update `firewall:` in `servers/fun-gru1/server.yml`.

## 5. DNS: cs becomes a CNAME (done 2026-12-02)

1. **Operator, n8n start form**: the Cloudflare node that updates the record after starting the instance must target `fun-gru1.davi.dev.br` instead of `cs.davi.dev.br` (record name `fun-gru1`, type `A`, content = the instance's new public IP, TTL 60, proxied **off**). If the node looks the record up by ID, use the `fun-gru1` record's ID (Cloudflare → DNS → the record, or the API's `GET /zones/<zone>/dns_records?name=fun-gru1.davi.dev.br`). Any "wait for DNS"/notification step that checks `cs.davi.dev.br` should check `fun-gru1.davi.dev.br`.
2. Then Cloudflare: replace `A cs -> <ip>` with `CNAME cs -> fun-gru1.davi.dev.br`, DNS only. Players keep using `cs.davi.dev.br`.
3. Check: `dig +short cs.davi.dev.br` → `fun-gru1.davi.dev.br.` then the instance IP.
4. Full cycle: `make stop HOST=fun-gru1`, start with the n8n form, `make status HOST=fun-gru1` → `DNS ok`, the `cs16` container `Up`, join `cs.davi.dev.br`, stats kept, a custom map downloads via fastdl.

## 6. Cleanup (only after step 5 is verified)

- **Done 2026-12-02.** Server: `sudo rm -rf /home/ec2-user/cs16`; `docker rmi cs16-legacy:cutover cs16-cstrike cstrike-custom cajuclc/cstrike-docker hello-world` (+ `docker rm clever_kalam`); `docker volume prune` for the legacy `steamcmd` volume.
- The old map content in the business bucket (`davi.dev.br/game/cs16/` only; the Operator deletes it in the console, the CLI user has no delete). The old `cs16 fastdl mirror` CloudFront distribution: disabled 2026-12-02; deleting it needs its CloudFront pricing plan cancelled first (Operator, console), then delete it.
- This repo: the legacy root files and their exceptions (done 2026-12-02).
