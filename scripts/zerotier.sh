#!/usr/bin/env bash
# scripts/zerotier.sh [--ssh-name <dns name>] <server> <command> [args...] -> manages the zerotier App's network
#   controller on the Server from the Operator's laptop (Makefile: make zt HOST=<server> CMD="<command> [args]").
#   status -> whether the controller is up, its address and version, and its networks (ID, name, members).
source "$(dirname "$0")/lib.sh"
need aws dig ssh python3

usage="usage: scripts/zerotier.sh [--ssh-name <dns name>] <server> status"
host='' args=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --ssh-name) [[ -n ${2:-} ]] || die "$1 needs a value. $usage"; host=$2; shift 2 ;;
    -*) die "unknown option $1. $usage" ;;
    *) args+=("$1"); shift ;;
  esac
done
[[ ${#args[@]} -ge 2 ]] || die "$usage"
server=${args[0]} cmd=${args[1]}
case $cmd in
  status) ;;
  *) die "unknown command $cmd. $usage" ;;
esac
host=${host:-$(server_cfg "$server" dns)}
target=$(operator_user)@$host
state=$(apps_dir)/zerotier/state
preflight "$server" "$host"

# The Server's half of zt_api, run there by bash: $1 state dir, $2 method, $3 path, $4 JSON body or ''.
# The token is read with sudo and handed to curl on stdin (-H @-): it is in no command line, not even the
# Server's, and never leaves the Server. Exit 3: no token yet; curl's own codes otherwise (7: nothing listening).
# shellcheck disable=SC2016  # expanded on the Server
ZT_REMOTE='set -euo pipefail
token=$(sudo cat "$1/authtoken.secret" 2>/dev/null) \
  || { echo "✗ no $1/authtoken.secret: the controller has never started (deploy the zerotier App)" >&2; exit 3; }
a=(-sS --fail-with-body -X "$2" -H @-)
[[ -z $4 ]] || a+=(-H "Content-Type: application/json" --data-binary "$4")
printf "X-ZT1-Auth: %s\n" "$token" | curl "${a[@]}" "http://127.0.0.1:9993$3"'

# zt_api <method> <path> [JSON body] -> the controller API's answer on stdout, e.g. zt_api GET /status.
#   Runs on the Server over SSH: the API only answers on the Server's loopback. On failure says why on stderr
#   and returns the exit code: 255 SSH failed, 3 no token yet, 7 controller down, 22 HTTP error (the API's
#   answer, e.g. {"error":...} for a 404, is still on stdout). The arguments are %q-quoted for the Server's
#   login shell (bash on Amazon Linux), so a JSON body with quotes and spaces arrives as one argument.
zt_api() {
  local rc=0
  ssh -n -o ConnectTimeout=10 "$target" \
    "$(printf 'bash -c %q zt-api %q %q %q %q' "$ZT_REMOTE" "$state" "$1" "$2" "${3:-}")" || rc=$?
  case $rc in
    0|3) ;;  # 3: the Server already said why
    255) printf '✗ SSH to %s failed\n' "$host" >&2 ;;
    7) printf '✗ controller: down (its API does not answer on %s; is the zerotier App up? make status HOST=%s)\n' \
         "$host" "$server" >&2 ;;
    *) printf '✗ controller API %s %s failed (curl exit %s)\n' "$1" "$2" "$rc" >&2 ;;
  esac
  return "$rc"
}

case $cmd in
  status)
    st=$(zt_api GET /status) || exit 1
    nets=$(zt_api GET /unstable/controller/network) || exit 1
    python3 -I - "$st" "$nets" <<'PY'
import json, sys
st, nets = (json.loads(a) for a in sys.argv[1:])
online = "online" if st.get("online") else "OFFLINE: it can't reach ZeroTier's roots (UDP 9993 open?)"
print(f"controller: up (address {st['address']}, version {st['version']}, {online})")
if not nets["data"]:
    print("no networks yet")
for n in nets["data"]:
    m = n.get("meta", {})
    print(f"  {n['id']}  {n.get('name') or '(no name)':<12} "
          f"{m.get('authorizedMemberCount', '?')}/{m.get('totalMemberCount', '?')} members authorized")
PY
    ;;
esac
