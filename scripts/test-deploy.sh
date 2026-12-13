#!/usr/bin/env bash
# scripts/test-deploy.sh -> deploy.sh, server.sh and aws-assets-bucket-setup.sh against stubbed aws/dig/sops/ssh/rsync. Run by CI and by `make lint`.
# Each case copies the tracked tree into a scratch git repo with a fake Server (test-srv) and App (demo),
# puts stubs first on PATH, runs the script and checks exit code, output and what would reach the Server.
# Nothing here talks to AWS, DNS or a real Server.
set -uo pipefail
root=$(git rev-parse --show-toplevel) || exit 1
fail=0

# --- fixture ---------------------------------------------------------------------
new_sandbox() {
  sb=$(mktemp -d)
  mkdir -p "$sb/repo" "$sb/bin" "$sb/remote"
  (cd "$root" && git ls-files -z --cached --others --exclude-standard | xargs -0 cp --parents -t "$sb/repo")
  mkdir -p "$sb/repo/servers/test-srv/apps/demo"
  cat >"$sb/repo/servers/test-srv/server.yml" <<'YML'
name: test-srv
region: sa-east-1
dns: test-srv.example.test
aws_name_tag: test-srv
assets_bucket: test-assets
YML
  printf 'services: {}\n' >"$sb/repo/servers/test-srv/apps/demo/compose.yml"
  printf 'hostname "demo"\nrcon_password "${RCON_PASSWORD}"\n' >"$sb/repo/servers/test-srv/apps/demo/game.cfg.template"
  printf '; admins\n"${ADMIN_STEAMID}" "${AMX_ADMIN_PASSWORD}" "abcdefghijklmnopqrstu" "c"\n' \
    >"$sb/repo/servers/test-srv/apps/demo/users.ini.template"
  printf 'RCON_PASSWORD=ENC[stub]\nsops_mac=ENC[stub]\n' >"$sb/repo/servers/test-srv/apps/demo/secrets.sops.env"
  git -C "$sb/repo" init -q
  git -C "$sb/repo" add -A
  git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qm fixture

  # Default world: instance running, DNS points at it, secrets decrypt fine.
  printf 'i-0stub\trunning\t198.51.100.7\n' >"$sb/aws.describe"
  printf 'some-cname.example.test.\n198.51.100.7\n' >"$sb/dig.out"
  printf 'RCON_PASSWORD=rcon-new-1\nAMX_ADMIN_PASSWORD=amx-new-2\nADMIN_STEAMID=STEAM_0:1:42\n' >"$sb/secrets.plain"

  cat >"$sb/bin/aws" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/aws.log"
[[ -e $STUB/aws.fail ]] && { echo "Unable to locate credentials" >&2; exit 255; }
case " $* " in
  *" describe-instances "*) cat "$STUB/aws.describe" ;;
  *" stop-instances "*) echo '{}' ;;
  *" sts get-caller-identity "*) echo '{}' ;;
  *" head-bucket "*) [[ -e $STUB/bucket.exists ]] || { echo "Not Found" >&2; exit 254; } ;;
  *" s3 sync s3://"*)  # aws s3 sync s3://<bucket>/<prefix>/ <dir> ...: mirror $STUB/s3/<bucket>/<prefix>/ into <dir>
    a=("$@"); src=${a[2]#s3://}; dst=${a[3]}
    [[ -e $STUB/s3.fail ]] && { echo "AccessDenied" >&2; exit 1; }
    rm -rf "$dst"; mkdir -p "$dst"; [[ -d $STUB/s3/$src ]] && cp -a "$STUB/s3/$src/." "$dst" ;;
esac
SH
  cat >"$sb/bin/dig" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/dig.log"
cat "$STUB/dig.out"
SH
  cat >"$sb/bin/sops" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/sops.log"
cat "$STUB/secrets.plain"
SH
  # ssh: record the call and the script it was fed. `ssh <target> bash -s -- <name> <dir> ...` (deploy's
  # remote part) really runs, in $STUB/remote<dir>, with docker/sudo/flock stubbed; else print a canned answer.
  cat >"$sb/bin/ssh" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/ssh.log"
rm -f "$STUB/ssh.script"
[[ -t 0 ]] || { cat >"$STUB/ssh.script"; cat "$STUB/ssh.script" >>"$STUB/ssh.stdin"; }
args=("$@")
if [[ ${args[1]:-} == bash && ${args[3]:-} == -- ]]; then
  a=("${args[@]:4}"); a[1]=$STUB/remote${a[1]}
  PATH="$STUB/remote-bin:$PATH" bash -s -- "${a[@]}" <"$STUB/ssh.script"
  exit
fi
[[ -e $STUB/ssh.out ]] && cat "$STUB/ssh.out"
exit 0
SH
  # rsync: record flags, copy SRC/ into $STUB/remote/<path of host:path>. With --itemize-changes (rendered/),
  # mirror like --checksum --delete does and print what changed the way rsync does (<f... / *deleting).
  cat >"$sb/bin/rsync" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/rsync.log"
args=("$@"); src=${args[-2]}; dst=$STUB/remote${args[-1]#*:}
mkdir -p "$dst"
if [[ " $* " == *" --itemize-changes "* ]]; then
  for f in "$dst"/*; do [[ -e $f && ! -e $src/${f##*/} ]] && { echo "*deleting   ${f##*/}"; rm -f "$f"; }; done
  for f in "$src"/*; do
    [[ -e $f ]] || continue
    cmp -s "$f" "$dst/${f##*/}" && continue
    echo "<f+++++++++ ${f##*/}"; cp -a "$f" "$dst/"
  done
  exit 0
fi
cp -a "$src/." "$dst"
SH
  # The Server's side of deploy: docker logs its calls (compose up fails while $STUB/up.fail exists),
  # sudo runs the command unprivileged (install: just the dir), flock always gets the lock. Both also
  # log to remote.log, which keeps their order (restore before up).
  mkdir -p "$sb/remote-bin"
  cat >"$sb/remote-bin/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/docker.log"
echo "docker $*" >>"$STUB/remote.log"
[[ " $* " == *" up "* && -e $STUB/up.fail ]] && { echo "compose up failed" >&2; exit 1; }
exit 0
SH
  cat >"$sb/remote-bin/sudo" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/sudo.log"
echo "$*" >>"$STUB/remote.log"
case $1 in
  install) mkdir -p "${@: -1}" ;;
  fun-app-state) ;;
  *) "$@" ;;
esac
SH
  printf '#!/bin/sh\nexit 0\n' >"$sb/remote-bin/flock"
  printf '#!/bin/sh\nexit 0\n' >"$sb/remote-bin/fun-app-state"
  chmod +x "$sb/bin/"* "$sb/remote-bin/"*
}

# with_content: the demo App takes its content from the assets bucket (prefix demo) and names maps
# in mapcycle.txt/maps.ini; the bucket holds custom_a (+ a sound), stock_a is stock.
with_content() {
  local a=$sb/repo/servers/test-srv/apps/demo
  printf 'prefix: demo\n' >"$a/content.yml"
  printf 'stock_a\ncustom_a\n' >"$a/mapcycle.txt"
  printf '; maps menu\n\nstock_a\ncustom_a Custom A\n' >"$a/maps.ini"
  printf 'stock_a\n' >"$a/stock-maps.txt"
  git -C "$sb/repo" add -A && git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qm content
  mkdir -p "$sb/s3/test-assets/demo/maps" "$sb/s3/test-assets/demo/sound/x"
  printf 'bsp' >"$sb/s3/test-assets/demo/maps/custom_a.bsp"
  printf 'wav' >"$sb/s3/test-assets/demo/sound/x/a.wav"
}
add_map() {  # add_map <file> <line>: commit a line into the demo App's map list
  printf '%s\n' "$2" >>"$sb/repo/servers/test-srv/apps/demo/$1"
  git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qam "add map"
}

# run <script> <args...>: runs in the sandbox, sets $rc and $out
run() {
  out=$(cd "$sb/repo" && env STUB="$sb" HOME="$sb/home" XDG_CACHE_HOME="$sb/cache" PATH="$sb/bin:$PATH" XDG_RUNTIME_DIR="$sb" "$@" 2>&1 </dev/null)
  rc=$?
}

check() {  # check <case name> <condition...>
  local name=$1; shift
  if "$@"; then echo "ok   $name"; else
    echo "FAIL $name"; echo "     exit=$rc"; while IFS= read -r l; do echo "     | $l"; done <<<"$out"; fail=1
  fi
}
refused()   { [[ $rc -ne 0 ]]; }
succeeded() { [[ $rc -eq 0 ]]; }
says()      { grep -qiE -- "$1" <<<"$out"; }
no_ssh()    { [[ ! -e $sb/ssh.log && ! -e $sb/rsync.log ]]; }
usage()     { says "usage: scripts/(deploy|server)\\.sh" && ! says "unbound variable"; }
last_up()   { grep " up " "$sb/docker.log" | tail -n1; }
recreated() { last_up | grep -q -- "--force-recreate"; }
secret()    { printf 'RCON_PASSWORD=%s\nAMX_ADMIN_PASSWORD=amx-new-2\nADMIN_STEAMID=STEAM_0:1:42\n' "$1" >"$sb/secrets.plain"; }
remote()    { cat "$sb/remote/opt/fun-servers/apps/$1" 2>/dev/null; }

# --- deploy: preflight ----------------------------------------------------------
new_sandbox
printf 'i-0stub\tstopped\tNone\n' >"$sb/aws.describe"
run scripts/deploy.sh test-srv demo
check "deploy refuses when the instance is stopped" \
  eval 'refused && says "stopped" && says "n8n" && no_ssh'
rm -rf "$sb"

new_sandbox
printf 'some-cname.example.test.\n203.0.113.9\n' >"$sb/dig.out"
run scripts/deploy.sh test-srv demo
check "deploy refuses when DNS doesn't point at the instance" \
  eval 'refused && says "DNS is stale" && says "203.0.113.9" && says "n8n" && no_ssh'
rm -rf "$sb"

new_sandbox
: >"$sb/aws.describe"
run scripts/deploy.sh test-srv demo
check "deploy refuses when no instance has the Server's Name tag" \
  eval 'refused && says "Name=test-srv" && no_ssh'
rm -rf "$sb"

new_sandbox
touch "$sb/aws.fail"
run scripts/deploy.sh test-srv demo
check "deploy refuses when AWS can't be asked" \
  eval 'refused && says "credentials" && no_ssh'
rm -rf "$sb"

new_sandbox
run scripts/deploy.sh --ssh-name other.example.test test-srv demo
check "--ssh-name checks DNS of the name it will SSH to" \
  eval 'grep -q "other.example.test" "$sb/dig.log" && ! grep -q "test-srv.example.test" "$sb/dig.log"'
rm -rf "$sb"

# --- deploy: what reaches the Server ---------------------------------------------
new_sandbox
run scripts/deploy.sh test-srv demo
check "deploy renders secrets into the App's templates" \
  eval 'succeeded && remote demo/rendered/game.cfg | grep -qx "rcon_password \"rcon-new-1\"" \
        && remote demo/rendered/users.ini | grep -qx "\"STEAM_0:1:42\" \"amx-new-2\" \"abcdefghijklmnopqrstu\" \"c\""'
check "rendered files are shipped owner-only to the container user, changed or not" \
  eval 'r=$(grep -- "rendered" "$sb/rsync.log") && grep -q -- "--chmod=D0700,F0600" <<<"$r" && grep -q -- "--chown=1000:1000" <<<"$r" \
        && grep -qE -- "-[a-z]*p[a-z]* " <<<"$r" && grep -q -- "--checksum" <<<"$r"'
check "App files are synced without the encrypted secrets or templates" \
  eval 'remote demo/compose.yml >/dev/null && [[ ! -e $sb/remote/opt/fun-servers/apps/demo/secrets.sops.env && ! -e $sb/remote/opt/fun-servers/apps/demo/game.cfg.template ]]'
check "no plaintext secret is left on the laptop" \
  eval '! grep -rqs --exclude=test-deploy.sh "rcon-new-1" "$sb/repo" && ! find "$sb" -maxdepth 1 -name "fun-deploy.*" | grep -q .'
check "compose runs on the Server under the App's project name" \
  eval 'grep -q "docker compose" "$sb/ssh.stdin" && grep -q "test-srv.example.test" "$sb/ssh.log" && grep -qE "(^| )demo( |$)" "$sb/ssh.log"'
rm -rf "$sb"

new_sandbox
run scripts/deploy.sh --name demo-test --port 27016 test-srv demo
check "--name/--port deploy side by side in their own folder and port" \
  eval 'succeeded && remote demo-test/.env | grep -qx "GAME_PORT=27016" && remote demo-test/rendered/game.cfg >/dev/null \
        && grep -qE "(^| )demo-test( |$)" "$sb/ssh.log"'
rm -rf "$sb"

# --- deploy/server.sh: option errors -------------------------------------------------
for opt in --name --port --ssh-name; do
  new_sandbox
  run scripts/deploy.sh test-srv demo "$opt"
  check "deploy with $opt last and no value prints usage" eval 'refused && says "$opt needs a value" && usage && no_ssh'
  rm -rf "$sb"
done
new_sandbox
run scripts/server.sh status test-srv --ssh-name
check "server.sh with --ssh-name last and no value prints usage" eval 'refused && says "needs a value" && usage'
rm -rf "$sb"

# --- deploy: recreate when rendered/ changed (single-file mounts keep the old file) ---------
new_sandbox
run scripts/deploy.sh test-srv demo
check "a first deploy brings the App up" eval 'succeeded && last_up >/dev/null'
run scripts/deploy.sh test-srv demo
check "a deploy with unchanged rendered files doesn't recreate the container" eval 'succeeded && last_up >/dev/null && ! recreated && ! says "recreating"'
secret rcon-new-2
run scripts/deploy.sh test-srv demo
check "a deploy that changes a rendered file recreates the container" \
  eval 'succeeded && recreated && says "rendered/ changed" && remote demo/rendered/game.cfg | grep -q rcon-new-2'
run scripts/deploy.sh test-srv demo
check "the deploy after that doesn't recreate again" eval 'succeeded && ! recreated'
rm -rf "$sb"

new_sandbox
run scripts/deploy.sh test-srv demo
secret rcon-new-2; touch "$sb/up.fail"
run scripts/deploy.sh test-srv demo
check "a failed compose up fails the deploy" eval 'refused'
rm "$sb/up.fail"
run scripts/deploy.sh test-srv demo
check "a rendered change whose deploy failed at compose up recreates on the next deploy" eval 'succeeded && recreated'
rm -rf "$sb"

new_sandbox  # an App deployed before rendered/ was hashed: no .rendered.sha256 on the Server yet
run scripts/deploy.sh test-srv demo
rm -f "$sb/remote/opt/fun-servers/apps/demo/.rendered.sha256"
run scripts/deploy.sh test-srv demo
check "no stored hash and identical rendered files: no recreate" eval 'succeeded && last_up >/dev/null && ! recreated'
check "the hash is stored for the next deploy, and the App sync leaves it alone" \
  eval '[[ -s $sb/remote/opt/fun-servers/apps/demo/.rendered.sha256 ]] && grep -E "apps/demo/$" "$sb/rsync.log" | grep -q -- "--exclude=/.rendered.sha256"'
rm -f "$sb/remote/opt/fun-servers/apps/demo/.rendered.sha256"
secret rcon-new-2
run scripts/deploy.sh test-srv demo
check "no stored hash and a changed rendered file: recreate" eval 'succeeded && recreated'
rm -rf "$sb"

# --- deploy: App state (issue #6) ------------------------------------------------------
new_sandbox
cat >"$sb/repo/servers/test-srv/apps/demo/compose.yml" <<'YML'
services:
  game:
    volumes:
      - ./rendered/game.cfg:/srv/game.cfg:ro
      - ./state/banned.cfg:/srv/banned.cfg
      - "./state/csstats.dat:/srv/data/csstats.dat"
YML
git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qam "demo has state"
run scripts/deploy.sh --name demo-test test-srv demo
check "deploy has the Server restore the state files compose mounts, before compose up" \
  eval 'succeeded && grep -qE "demo-test .*banned.cfg csstats.dat" "$sb/ssh.log" \
        && awk "/fun-app-state restore/{r=NR} /compose .*up -d/{u=NR} END{exit !(r && u && r<u)}" "$sb/ssh.stdin"'
check "deploy never syncs over or deletes the App's state/ on the Server" \
  eval 'grep -v "/rendered/$" "$sb/rsync.log" | grep -q -- "--exclude=/state/"'
rm -rf "$sb"

new_sandbox
run scripts/deploy.sh test-srv demo
check "an App without state mounts restores nothing" \
  eval 'succeeded && ! grep -q "banned.cfg" "$sb/ssh.log" && ! grep -qs "fun-app-state" "$sb/sudo.log"'
rm -rf "$sb"

new_sandbox
printf '{"name": "lan", "routes": [{"target": "<lan range>"}]}\n' >"$sb/repo/servers/test-srv/apps/demo/network.json"
git -C "$sb/repo" add -A && git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qm "a data file in the App"
run scripts/deploy.sh test-srv demo
check "a plain data file in the App folder (zerotier's network.json) deploys, shipped as committed" \
  eval 'succeeded && remote demo/network.json | grep -q "\"lan\""'
rm -rf "$sb"

# --- deploy: App state as a whole directory (issue #16) --------------------------------
new_sandbox
cat >"$sb/repo/servers/test-srv/apps/demo/compose.yml" <<'YML'
services:
  ctl:
    volumes:
      - ./state:/var/lib/ctl
YML
git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qam "demo state is a directory"
run scripts/deploy.sh test-srv demo
check "deploy has the Server restore an App's whole state dir mount, before compose up, with no files listed" \
  eval 'succeeded && grep -qx "fun-app-state restore demo" "$sb/remote.log" \
        && awk "/^fun-app-state restore/{r=NR} /compose .*up -d/{u=NR} END{exit !(r && u && r<u)}" "$sb/remote.log"'
rm -rf "$sb"

new_sandbox
cat >"$sb/repo/servers/test-srv/apps/demo/compose.yml" <<'YML'
services:
  ctl:
    volumes:
      - "./state/:/var/lib/ctl:rw"
YML
git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qam "demo state is a directory"
run scripts/deploy.sh test-srv demo
check "a ./state/ mount (quoted, trailing slash, mode) is a whole-directory state mount too" \
  eval 'succeeded && grep -qx "fun-app-state restore demo" "$sb/remote.log"'
rm -rf "$sb"

new_sandbox
printf 'RCON_PASSWORD=rcon-new-1\nAMX_ADMIN_PASSWORD=amx-new-2\nADMIN_STEAMID=REPLACE_ME\n' >"$sb/secrets.plain"
run scripts/deploy.sh test-srv demo
check "a REPLACE_ME secret drops its line, loudly" \
  eval 'succeeded && says "ADMIN_STEAMID.*REPLACE_ME" && ! remote demo/rendered/users.ini | grep -q "REPLACE_ME\|amx-new-2" \
        && remote demo/rendered/users.ini | grep -q "^; admins"'
rm -rf "$sb"

new_sandbox
printf 'RCON_PASSWORD=a"; quit; "\nAMX_ADMIN_PASSWORD=x\nADMIN_STEAMID=STEAM_0:1:42\n' >"$sb/secrets.plain"
run scripts/deploy.sh test-srv demo
check "a secret that could break out of a quoted cfg value is refused" \
  eval 'refused && says "RCON_PASSWORD" && no_ssh'
rm -rf "$sb"

new_sandbox
printf 'RCON_PASSWORD=rcon-new-1\nAMX_ADMIN_PASSWORD=amx-new-2\n' >"$sb/secrets.plain"
run scripts/deploy.sh test-srv demo
check "a template placeholder with no secret is refused" \
  eval 'refused && says "ADMIN_STEAMID" && no_ssh'
rm -rf "$sb"

new_sandbox
touch "$sb/aws.fail"
SKIP_AWS_CHECK=1 run scripts/deploy.sh test-srv demo
check "SKIP_AWS_CHECK=1 deploys without AWS, with a loud warning" \
  eval 'succeeded && says "SKIP_AWS_CHECK=1: NOT checking" && [[ ! -e $sb/aws.log ]] && remote demo/rendered/game.cfg >/dev/null'
rm -rf "$sb"

# --- deploy: the real cs16 App's Reunion salt (issue #12) ------------------------------
# cs16_secrets <REUNION_SALT line or nothing>: the cs16 App, minus its content (not under test here).
cs16_secrets() {
  printf 'RCON_PASSWORD=rcon-new-1\nAMX_ADMIN_PASSWORD=amx-new-2\nADMIN_STEAMID=STEAM_0:1:42\n%s%s' \
    "$(for n in 2 3 4 5 6; do printf 'ADMIN%s_STEAMID=STEAM_0:0:%s\nADMIN%s_PASSWORD=pw-%s\n' "$n" "$n" "$n" "$n"; done)"$'\n' \
    "$1" >"$sb/secrets.plain"
  git -C "$sb/repo" rm -q servers/fun-gru1/apps/cs16/content.yml
  git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qm "cs16 without content"
}
salt=0123456789abcdef0123456789abcdef

new_sandbox
cs16_secrets "REUNION_SALT=$salt"$'\n'
run scripts/deploy.sh fun-gru1 cs16
check "cs16 deploy renders reunion.cfg with REUNION_SALT as Reunion's hash salt" \
  eval 'succeeded && remote cs16/rendered/reunion.cfg | grep -qx "SteamIdHashSalt = $salt"'
check "cs16 lets plain protocol 47/48 clients in, with an ID by IP (Reunion type 3)" \
  eval 'remote cs16/rendered/reunion.cfg | grep -qx "cid_NoSteam47 = 3" && remote cs16/rendered/reunion.cfg | grep -qx "cid_NoSteam48 = 3"'
rm -rf "$sb"

new_sandbox
cs16_secrets $'REUNION_SALT=REPLACE_ME\n'
run scripts/deploy.sh fun-gru1 cs16
check "cs16 deploy refuses while REUNION_SALT is REPLACE_ME (never Reunion unsalted)" \
  eval 'refused && says "REUNION_SALT" && no_ssh'
check "a required secret left REPLACE_ME is one error, not also a dropped-line warning" \
  eval 'says "requires REUNION_SALT" && ! says "dropped line"'
rm -rf "$sb"

new_sandbox
cs16_secrets ''
run scripts/deploy.sh fun-gru1 cs16
check "cs16 deploy refuses when the secrets have no REUNION_SALT" \
  eval 'refused && says "REUNION_SALT" && no_ssh'
rm -rf "$sb"

# --- deploy: App content from the assets bucket -----------------------------------
new_sandbox
with_content
run scripts/deploy.sh test-srv demo
check "deploy syncs the App's bucket prefix into content/ on the Server" \
  eval 'succeeded && grep -q "s3 sync s3://test-assets/demo/ " "$sb/aws.log" \
        && remote demo/content/maps/custom_a.bsp >/dev/null && remote demo/content/sound/x/a.wav >/dev/null'
check "content is synced exactly (deletes what left the bucket)" \
  eval 'grep -E -- "--delete" "$sb/rsync.log" | grep -q "demo/content/"'
check "syncing the App folder leaves content/ alone" \
  eval 'grep -E "apps/demo/$" "$sb/rsync.log" | grep -q -- "--exclude=/content/"'
rm -rf "$sb"

new_sandbox
run scripts/deploy.sh test-srv demo
check "an App without content.yml doesn't touch the bucket" \
  eval 'succeeded && ! grep -q "s3 sync" "$sb/aws.log" && [[ ! -e $sb/remote/opt/fun-servers/apps/demo/content ]]'
rm -rf "$sb"

new_sandbox
with_content
add_map mapcycle.txt de_missing
run scripts/deploy.sh test-srv demo
check "deploy refuses a map in mapcycle.txt that isn't in the content" \
  eval 'refused && says "de_missing" && says "mapcycle.txt" && says "s3://test-assets/demo/maps/de_missing.bsp" && no_ssh'
rm -rf "$sb"

new_sandbox
with_content
add_map maps.ini "fy_gone Gone map"
run scripts/deploy.sh test-srv demo
check "deploy refuses a map in maps.ini that isn't in the content" \
  eval 'refused && says "fy_gone" && says "maps.ini" && no_ssh'
rm -rf "$sb"

new_sandbox
with_content
mkdir -p "$sb/repo/servers/test-srv/apps/demo/addons/amxmodx/configs"
printf '# x.wav in a comment\nHEADSHOT SOUNDS =   x/a.wav , x/gone.wav\nSOUND = 1 REQUIREDKILLS 3 =  x/a.wav\nSOUND = 1 MESSAGE @  %%s is on TRIPLE KILL!\nSOUND = 2 REQUIREDKILLS 5 =  x/gone2.wav\n' \
  >"$sb/repo/servers/test-srv/apps/demo/addons/amxmodx/configs/AQS.ini"
git -C "$sb/repo" add -A && git -C "$sb/repo" -c user.name=t -c user.email=t@t commit -qm aqs
run scripts/deploy.sh test-srv demo
check "deploy refuses a sound in AQS.ini that isn't in the content" \
  eval 'refused && says "x/gone.wav" && says "x/gone2.wav" && ! says "sound x/a.wav" && says "s3://test-assets/demo/sound/x/gone.wav" && no_ssh'
rm -rf "$sb"

new_sandbox
with_content
touch "$sb/s3.fail"
run scripts/deploy.sh test-srv demo
check "deploy refuses when the content can't be fetched" \
  eval 'refused && says "s3://test-assets/demo/" && no_ssh'
rm -rf "$sb"

# --- aws-assets-bucket-setup.sh ------------------------------------------------------
new_sandbox
run scripts/aws-assets-bucket-setup.sh test-srv
check "bucket setup creates the Server's assets bucket in its region" \
  eval 'succeeded && grep -q "create-bucket --bucket test-assets .*LocationConstraint=sa-east-1" "$sb/aws.log"'
check "the bucket policy lets anyone read objects, nothing else" \
  eval 'p=$(grep "put-bucket-policy" "$sb/aws.log") && grep -q "\"s3:GetObject\"" <<<"$p" && grep -q "arn:aws:s3:::test-assets/\*" <<<"$p" \
        && ! grep -qE "s3:(List|Put|Delete)|s3:\*" <<<"$p"'
check "ACLs stay off: public access only through the bucket policy" \
  eval 'grep -q "put-public-access-block.*BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false" "$sb/aws.log" \
        && grep -q "put-bucket-ownership-controls.*BucketOwnerEnforced" "$sb/aws.log"'
check "the bucket is tagged as a fun resource of its Server" \
  eval 'grep -q "put-bucket-tagging --bucket test-assets --tagging TagSet=\[{Key=project,Value=fun-servers},{Key=server,Value=test-srv}\]" "$sb/aws.log"'
rm -rf "$sb"

new_sandbox
touch "$sb/bucket.exists"
run scripts/aws-assets-bucket-setup.sh test-srv
check "bucket setup rerun on an existing bucket only re-applies its settings" \
  eval 'succeeded && ! grep -q "create-bucket " "$sb/aws.log" && grep -q "put-bucket-policy" "$sb/aws.log" && grep -q "put-bucket-versioning" "$sb/aws.log"'
rm -rf "$sb"

# --- server.sh status / stop ----------------------------------------------------------
new_sandbox
printf 'demo-hlds-1  Up 5 minutes  0.0.0.0:27016->27016/udp\n' >"$sb/ssh.out"
run scripts/server.sh status test-srv
check "status shows instance, DNS and running containers" \
  eval 'succeeded && says "running" && says "198.51.100.7" && says "DNS ok" && says "demo-hlds-1"'
rm -rf "$sb"

new_sandbox
printf 'i-0stub\tstopped\tNone\n' >"$sb/aws.describe"
run scripts/server.sh status test-srv
check "status of a stopped Server points to the n8n form and skips SSH" \
  eval 'succeeded && says "stopped" && says "n8n" && [[ ! -e $sb/ssh.log ]]'
rm -rf "$sb"

new_sandbox
touch "$sb/aws.fail"
run scripts/server.sh status test-srv
check "status without AWS credentials still reports DNS and containers" \
  eval 'succeeded && says "AWS: unavailable" && says "198.51.100.7"'
rm -rf "$sb"

new_sandbox
run scripts/server.sh stop --yes test-srv
check "stop stops the instance found by Name tag" \
  eval 'succeeded && grep -q "stop-instances.*--instance-ids i-0stub" "$sb/aws.log"'
rm -rf "$sb"

new_sandbox
run scripts/server.sh stop test-srv </dev/null
check "stop without --yes and no terminal to confirm refuses" \
  eval 'refused && ! grep -q "stop-instances" "$sb/aws.log"'
rm -rf "$sb"

new_sandbox
printf 'i-0stub\tstopped\tNone\n' >"$sb/aws.describe"
run scripts/server.sh stop --yes test-srv
check "stop of an already stopped Server is a no-op" \
  eval 'succeeded && says "already stopped" && ! grep -q "stop-instances" "$sb/aws.log"'
rm -rf "$sb"

((fail)) && exit 1
echo "✓ deploy tests passed"
