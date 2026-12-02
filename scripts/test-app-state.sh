#!/usr/bin/env bash
# scripts/test-app-state.sh -> the on-Server App state script (ansible/roles/app_state/files/fun-app-state)
# against a stubbed `aws` whose S3 is a local directory. Run by CI and by `make lint`. Nothing talks to AWS.
set -uo pipefail
root=$(git rev-parse --show-toplevel) || exit 1
script=$root/ansible/roles/app_state/files/fun-app-state
fail=0

new_sandbox() {
  sb=$(mktemp -d)
  mkdir -p "$sb/bin" "$sb/apps" "$sb/s3/test-bucket"
  cat >"$sb/app-state.env" <<ENV
BUCKET=test-bucket
PREFIX=test-srv
APPS_DIR=$sb/apps
STATE_OWNER=$(id -u):$(id -g)
ENV
  # aws stub: `aws s3 sync SRC DST [--flags]`, s3://<bucket>/<key> maps to $STUB/s3/<bucket>/<key>
  cat >"$sb/bin/aws" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/aws.log"
[[ -e $STUB/aws.fail ]] && { echo "upload failed: AccessDenied" >&2; exit 1; }
[[ $1 == s3 && $2 == sync ]] || { echo "stub: unsupported: $*" >&2; exit 2; }
map() { [[ $1 == s3://* ]] && echo "$STUB/s3/${1#s3://}" || echo "$1"; }
paths=(); for a in "${@:3}"; do [[ $a == --* ]] || paths+=("$a"); done
src=$(map "${paths[0]}") dst=$(map "${paths[1]}")
[[ -d $src ]] || exit 0   # like aws: an empty prefix syncs nothing
mkdir -p "$dst"
cp -a "$src/." "$dst/"
SH
  chmod +x "$sb/bin/aws"
}

run() {
  out=$(env STUB="$sb" PATH="$sb/bin:$PATH" FUN_APP_STATE_CONF="$sb/app-state.env" "$script" "$@" 2>&1 </dev/null)
  rc=$?
}

check() {  # check <case name> <condition...>
  local name=$1; shift
  if "$@"; then echo "ok   $name"; else
    echo "FAIL $name"; echo "     exit=$rc"; while IFS= read -r l; do echo "     | $l"; done <<<"$out"; fail=1
  fi
}
succeeded() { [[ $rc -eq 0 ]]; }
refused()   { [[ $rc -ne 0 ]]; }
says()      { grep -qiE -- "$1" <<<"$out"; }
backup_of() { cat "$sb/s3/test-bucket/test-srv/$1" 2>/dev/null; }

# --- restore (called by deploy.sh before `docker compose up`) ----------------------
new_sandbox
mkdir -p "$sb/s3/test-bucket/test-srv/demo/state"
printf 'banid 0 STEAM_0:0:1\n' >"$sb/s3/test-bucket/test-srv/demo/state/banned.cfg"
run restore demo banned.cfg csstats.dat
check "restore into an empty state dir pulls the latest backup" \
  eval 'succeeded && grep -qx "banid 0 STEAM_0:0:1" "$sb/apps/demo/state/banned.cfg" && says "restored"'
rm -rf "$sb"

new_sandbox
mkdir -p "$sb/apps/demo/state" "$sb/s3/test-bucket/test-srv/demo/state"
printf 'live\n' >"$sb/apps/demo/state/vault.ini"
printf 'old\n' >"$sb/s3/test-bucket/test-srv/demo/state/vault.ini"
run restore demo vault.ini
check "restore never overwrites state that is already on the Server" \
  eval 'succeeded && grep -qx live "$sb/apps/demo/state/vault.ini" && [[ ! -e $sb/aws.log ]]'
rm -rf "$sb"

new_sandbox
run restore demo banned.cfg listip.cfg csstats.dat
check "with no backup yet, restore creates each listed file empty (a bind mount needs a file, not a dir)" \
  eval 'succeeded && [[ -f $sb/apps/demo/state/banned.cfg && ! -s $sb/apps/demo/state/banned.cfg && -f $sb/apps/demo/state/csstats.dat ]]'
rm -rf "$sb"

new_sandbox
run restore demo ../escape.cfg
check "restore refuses a file name outside the state dir" \
  eval 'refused && [[ ! -e $sb/apps/demo/escape.cfg ]]'
rm -rf "$sb"

new_sandbox
touch "$sb/aws.fail"
run restore demo banned.cfg
check "restore that can't read the bucket fails and creates nothing (a later backup would overwrite good state)" \
  eval 'refused && [[ ! -e $sb/apps/demo/state/banned.cfg ]]'
rm -rf "$sb"

# --- state as a whole directory tree (issue #16: a controller's identity and network database) ---------
new_sandbox
mkdir -p "$sb/s3/test-bucket/test-srv/ctl/state/controller.d/network/abc"
printf 'identity\n' >"$sb/s3/test-bucket/test-srv/ctl/state/identity.secret"
printf '{"id":"m1"}\n' >"$sb/s3/test-bucket/test-srv/ctl/state/controller.d/network/abc/m1.json"
run restore ctl
check "restore of an empty state dir with no files listed brings back its subdirectories" \
  eval 'succeeded && grep -qx identity "$sb/apps/ctl/state/identity.secret" \
        && grep -qx "{\"id\":\"m1\"}" "$sb/apps/ctl/state/controller.d/network/abc/m1.json"'
check "restored state keeps the state dir owner-only" \
  eval '[[ $(stat -c %a "$sb/apps/ctl/state") == 700 ]]'
rm -rf "$sb"

new_sandbox
mkdir -p "$sb/apps/ctl/state/controller.d/network" "$sb/s3/test-bucket/test-srv/ctl/state/controller.d/network"
printf 'live\n' >"$sb/apps/ctl/state/controller.d/network/abc.json"
printf 'old\n' >"$sb/s3/test-bucket/test-srv/ctl/state/controller.d/network/abc.json"
printf 'old\n' >"$sb/s3/test-bucket/test-srv/ctl/state/identity.secret"
run restore ctl
check "restore never overwrites a state dir whose only files are in subdirectories" \
  eval 'succeeded && grep -qx live "$sb/apps/ctl/state/controller.d/network/abc.json" \
        && [[ ! -e $sb/apps/ctl/state/identity.secret && ! -e $sb/aws.log ]]'
rm -rf "$sb"

new_sandbox
mkdir -p "$sb/apps/ctl/state/controller.d/network/abc"
printf '{"id":"m2"}\n' >"$sb/apps/ctl/state/controller.d/network/abc/m2.json"
run backup
check "backup uploads nested directories" \
  eval 'succeeded && backup_of ctl/state/controller.d/network/abc/m2.json | grep -qx "{\"id\":\"m2\"}"'
rm -rf "$sb"

# --- backup (shutdown unit and daily timer) --------------------------------------------
new_sandbox
mkdir -p "$sb/apps/demo/state" "$sb/apps/demo-test/state" "$sb/apps/nostate"
printf 'banid 0 STEAM_0:0:2\n' >"$sb/apps/demo/state/banned.cfg"
printf 'stats\n' >"$sb/apps/demo-test/state/csstats.dat"
run backup
check "backup uploads every App's state dir under the Server's prefix" \
  eval 'succeeded && backup_of demo/state/banned.cfg | grep -qx "banid 0 STEAM_0:0:2" \
        && backup_of demo-test/state/csstats.dat | grep -qx stats && [[ ! -e $sb/s3/test-bucket/test-srv/nostate ]]'
rm -rf "$sb"

new_sandbox
mkdir -p "$sb/apps/demo/state"
printf 'x\n' >"$sb/apps/demo/state/vault.ini"
touch "$sb/aws.fail"
run backup
check "a failed upload makes backup fail loudly" \
  eval 'refused && says "demo" && says "AccessDenied"'
rm -rf "$sb"

new_sandbox
run backup
check "backup with no App state is a no-op" eval 'succeeded && [[ ! -e $sb/aws.log ]]'
rm -rf "$sb"

((fail)) && exit 1
echo "✓ app state tests passed"
