#!/usr/bin/env bash
# scripts/test-zerotier.sh -> zerotier.sh against stubbed aws/dig/ssh. Run by CI and by `make lint`.
# The fake ssh runs the remote command it is given, as the Server's shell would, with sudo and curl stubbed:
# the fake curl plays the controller's local API (canned JSON in $STUB/api/, every request logged to api.log).
# Nothing here talks to AWS, DNS, ZeroTier or a real Server.
set -uo pipefail
root=$(git rev-parse --show-toplevel) || exit 1
fail=0
token=stub-token-0123456789

# --- fixture ---------------------------------------------------------------------
new_sandbox() {
  sb=$(mktemp -d)
  mkdir -p "$sb/repo" "$sb/bin" "$sb/remote-bin" "$sb/api"
  (cd "$root" && git ls-files -z --cached --others --exclude-standard | xargs -0 cp --parents -t "$sb/repo")
  git -C "$sb/repo" init -q

  # Default world: instance running, DNS points at it, the controller is up with one network.
  printf 'i-0stub\trunning\t198.51.100.7\n' >"$sb/aws.describe"
  printf '198.51.100.7\n' >"$sb/dig.out"
  printf '%s' "$token" >"$sb/token"
  printf '{"address":"aaaaaaaaaa","online":true,"version":"1.14.2"}' >"$sb/api/GET_status"
  printf '{"data":[{"id":"aaaaaaaaaa000001","name":"wc3","meta":{"totalMemberCount":3,"authorizedMemberCount":2}}],"meta":{"networkCount":1}}' \
    >"$sb/api/GET_unstable_controller_network"

  cat >"$sb/bin/aws" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/aws.log"
[[ -e $STUB/aws.fail ]] && { echo "Unable to locate credentials" >&2; exit 255; }
case " $* " in *" describe-instances "*) cat "$STUB/aws.describe" ;; esac
SH
  cat >"$sb/bin/dig" <<'SH'
#!/usr/bin/env bash
cat "$STUB/dig.out"
SH
  # ssh [-n] [-o x]... <target> <command>: log it, then run <command> as the Server's login shell would.
  cat >"$sb/bin/ssh" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/ssh.log"
while [[ $1 == -* ]]; do [[ $1 == -o ]] && shift; shift; done
shift  # target
PATH="$STUB/remote-bin:$PATH" bash -c "$*" </dev/null
SH
  # sudo: only reading the controller's auth token is expected; it fails like cat when there is none.
  cat >"$sb/remote-bin/sudo" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/sudo.log"
[[ $1 == cat && $2 == /opt/fun-servers/apps/zerotier/state/authtoken.secret ]] || { echo "unexpected sudo $*" >&2; exit 99; }
[[ -e $STUB/token ]] || { echo "cat: $2: No such file or directory" >&2; exit 1; }
cat "$STUB/token"
SH
  # curl: the controller API on 127.0.0.1:9993. Logs "<method> <path> <body>" and the auth header it got on
  # stdin (-H @-). Answers $STUB/api/<method>_<path with / as _>, else 404. $STUB/api.down: connection refused.
  cat >"$sb/remote-bin/curl" <<'SH'
#!/usr/bin/env bash
method=GET body='' url=''
while [[ $# -gt 0 ]]; do
  case $1 in
    -X) method=$2; shift 2 ;;
    --data-binary) body=$2; shift 2 ;;
    -H) [[ $2 == @- ]] && cat >>"$STUB/api.headers"; shift 2 ;;
    http://*) url=$1; shift ;;
    *) shift ;;
  esac
done
[[ -e $STUB/api.down ]] && { echo "curl: (7) Failed to connect to 127.0.0.1 port 9993" >&2; exit 7; }
[[ $url == http://127.0.0.1:9993/* ]] || { echo "unexpected url $url" >&2; exit 98; }
path=${url#http://127.0.0.1:9993}
echo "$method $path $body" >>"$STUB/api.log"
f=$STUB/api/${method}${path//\//_}
[[ -e $f ]] || { echo '{"error":"not found"}'; echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
cat "$f"
SH
  chmod +x "$sb/bin/"* "$sb/remote-bin/"*
}

# run <args...>: runs scripts/zerotier.sh in the sandbox, sets $rc and $out
run() {
  out=$(cd "$sb/repo" && env STUB="$sb" HOME="$sb/home" PATH="$sb/bin:$PATH" scripts/zerotier.sh "$@" 2>&1 </dev/null)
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
no_ssh()    { [[ ! -e $sb/ssh.log ]]; }
usage()     { says "usage: scripts/zerotier\\.sh" && ! says "unbound variable"; }

# --- usage ----------------------------------------------------------------------------
new_sandbox
run fun-gru1 frobnicate
check "an unknown subcommand prints usage, before any AWS or SSH" \
  eval 'refused && says "unknown command frobnicate" && usage && no_ssh && [[ ! -e $sb/aws.log ]]'
run fun-gru1
check "no subcommand prints usage" eval 'refused && usage && no_ssh'
rm -rf "$sb"

# --- preflight ------------------------------------------------------------------------
new_sandbox
printf 'i-0stub\tstopped\tNone\n' >"$sb/aws.describe"
run fun-gru1 status
check "refuses when the instance is stopped, pointing to the n8n form" \
  eval 'refused && says "stopped" && says "n8n" && no_ssh'
rm -rf "$sb"

new_sandbox
printf '203.0.113.9\n' >"$sb/dig.out"
run fun-gru1 status
check "refuses when DNS doesn't point at the instance" \
  eval 'refused && says "DNS is stale" && says "203.0.113.9" && no_ssh'
rm -rf "$sb"

# --- status ---------------------------------------------------------------------------
new_sandbox
run fun-gru1 status
check "status says the controller is up, with its address and version" \
  eval 'succeeded && says "controller: up" && says "aaaaaaaaaa" && says "1\.14\.2"'
check "status lists each network: ID, name and authorized/total members" \
  eval 'grep -qE "aaaaaaaaaa000001 +wc3 +2/3" <<<"$out"'
check "status SSHes to the Server by its DNS name and reads the API with GETs only" \
  eval 'grep -q "fun-gru1.davi.dev.br" "$sb/ssh.log" && ! grep -qv "^GET " "$sb/api.log"'
check "the auth token is read on the Server and sent to the API, never through the laptop" \
  eval 'grep -qx "X-ZT1-Auth: $token" "$sb/api.headers" && ! grep -q "$token" "$sb/ssh.log" && ! says "$token"'
rm -rf "$sb"

new_sandbox
printf '{"data":[],"meta":{"networkCount":0}}' >"$sb/api/GET_unstable_controller_network"
run fun-gru1 status
check "status of a controller with no network says so" \
  eval 'succeeded && says "controller: up" && says "no networks"'
rm -rf "$sb"

new_sandbox
touch "$sb/api.down"
run fun-gru1 status
check "status of a controller that doesn't answer says it is down, and fails" \
  eval 'refused && says "controller: down" && ! says "controller: up"'
rm -rf "$sb"

new_sandbox
rm "$sb/token"
run fun-gru1 status
check "status before the controller ever started says to deploy it, and fails" \
  eval 'refused && says "never started" && says "deploy" && [[ ! -e $sb/api.log ]]'
rm -rf "$sb"

((fail)) && exit 1
echo "✓ zerotier tests passed"
