#!/usr/bin/env bash
# scripts/test-deploy.sh -> deploy.sh and server.sh against stubbed aws/dig/sops/ssh/rsync. Run by CI and by `make lint`.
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
  # ssh: record the call and the script it was fed; print a canned answer
  cat >"$sb/bin/ssh" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/ssh.log"
[[ -t 0 ]] || cat >>"$STUB/ssh.stdin"
[[ -e $STUB/ssh.out ]] && cat "$STUB/ssh.out"
exit 0
SH
  # rsync: record flags, copy SRC/ into $STUB/remote/<path of host:path>
  cat >"$sb/bin/rsync" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/rsync.log"
args=("$@"); src=${args[-2]}; dst=${args[-1]#*:}
mkdir -p "$STUB/remote$dst"
cp -a "$src/." "$STUB/remote$dst"
SH
  chmod +x "$sb/bin/"*
}

# run <script> <args...>: runs in the sandbox, sets $rc and $out
run() {
  out=$(cd "$sb/repo" && env STUB="$sb" PATH="$sb/bin:$PATH" XDG_RUNTIME_DIR="$sb" "$@" 2>&1 </dev/null)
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
run scripts/deploy.sh --host other.example.test test-srv demo
check "--host checks DNS of the name it will SSH to" \
  eval 'grep -q "other.example.test" "$sb/dig.log" && ! grep -q "test-srv.example.test" "$sb/dig.log"'
rm -rf "$sb"

# --- deploy: what reaches the Server ---------------------------------------------
new_sandbox
run scripts/deploy.sh test-srv demo
check "deploy renders secrets into the App's templates" \
  eval 'succeeded && remote demo/rendered/game.cfg | grep -qx "rcon_password \"rcon-new-1\"" \
        && remote demo/rendered/users.ini | grep -qx "\"STEAM_0:1:42\" \"amx-new-2\" \"abcdefghijklmnopqrstu\" \"c\""'
check "rendered files are shipped owner-only to the container user" \
  eval 'grep -- "rendered" "$sb/rsync.log" | grep -q -- "--chmod=D0700,F0600" && grep -- "rendered" "$sb/rsync.log" | grep -q -- "--chown=1000:1000"'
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
git -C "$sb/repo" commit -qam "demo has state"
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
  eval 'succeeded && ! grep -q "banned.cfg" "$sb/ssh.log"'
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
