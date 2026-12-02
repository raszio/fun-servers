#!/usr/bin/env bash
# scripts/zerotier.sh [--ssh-name <dns name>] <server> <command> [args...] -> manages the zerotier App's network
#   controller on the Server from the Operator's laptop (Makefile: make zt HOST=<server> CMD="<command> [args]").
#   status -> whether the controller is up, its address and version, its networks (ID, name, members), and the
#             committed network's ID with how many members are online (address in the controller's peer table:
#             members check in every 60 s, a peer is dropped ~8 min after it goes quiet).
#   apply  -> makes the controller's network match servers/<server>/apps/zerotier/network.json (the committed
#             definition: the network ID is never in git). Finds the network by the definition's name, creates
#             it if missing, else POSTs the whole definition again: idempotent (an unchanged network keeps its
#             revision). Refuses if more than one network has that name.
#   members -> the committed network's members: name, device ID, ZeroTier IP, approved, last seen (online with the
#             age of the newest packet on a direct path, "online (relayed)", or offline). Members that joined and
#             wait for approval are listed first, marked "!".
#   authorize <device-id> <name> -> approves and names a member; deauthorize <device-id> -> revokes approval, keeps
#             the member; rename <device-id> <name>; remove <device-id> -> deletes the member (a still-joined device
#             comes back, waiting for approval). All four refuse a device that isn't a member yet.
#   Device IDs (10 hex) and names (<person>-<device>, lowercase a-z 0-9) are checked before any AWS or SSH call.
source "$(dirname "$0")/lib.sh"
need aws dig ssh python3

usage="usage: scripts/zerotier.sh [--ssh-name <dns name>] <server> status|apply|members
       | authorize <device-id> <name> | deauthorize <device-id> | rename <device-id> <name> | remove <device-id>
  (<device-id>: 10 hex characters, from zerotier-cli info; <name>: <person>-<device>, lowercase a-z 0-9, e.g. joao-pc)"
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
cmd_args=("${args[@]:2}")
def_file=servers/$server/apps/zerotier/network.json

# need_args <n>: the subcommand takes exactly n arguments. check_id / check_name: refuse a bad one (ASCII only:
# in a UTF-8 locale [a-z] also matches letters like ã).
need_args() { [[ ${#cmd_args[@]} -eq $1 ]] || die "$cmd takes $1 argument(s), got ${#cmd_args[@]}. $usage"; }
check_id() {
  local LC_ALL=C
  [[ $1 =~ ^[0-9a-f]{10}$ ]] \
    || die "bad device ID '$1': it is 10 hex characters (0-9 a-f), the 3rd field of the device's zerotier-cli info"
}
check_name() {
  local LC_ALL=C
  [[ $1 =~ ^[a-z0-9]+(-[a-z0-9]+)+$ ]] \
    || die "bad name '$1': use <person>-<device>, lowercase a-z 0-9 joined by single hyphens (e.g. joao-pc)"
}
case $cmd in
  status) need_args 0 ;;
  members) need_args 0 ;;
  authorize|rename) need_args 2; check_id "${cmd_args[0]}"; check_name "${cmd_args[1]}" ;;
  deauthorize|remove) need_args 1; check_id "${cmd_args[0]}" ;;
  apply)
    need_args 0
    [[ -f $def_file ]] || die "no network definition: $def_file"
    # The definition, compact (one argument, no newlines); refused here if it isn't JSON with a name.
    body=$(python3 -I -c 'import json, sys
d = json.load(open(sys.argv[1]))
assert isinstance(d, dict) and isinstance(d.get("name"), str) and d["name"], "no \"name\""
print(json.dumps(d, separators=(",", ":")))' "$def_file" 2>&1) || die "$def_file is not a valid network definition: ${body##*$'\n'}"
    [[ -z $(git status --porcelain -- "$def_file" 2>/dev/null) ]] \
      || warn "$def_file has uncommitted changes: applying them anyway"
    ;;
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

# net_ids <GET /unstable/controller/network answer> <name> -> the IDs of the networks with that name, one per line.
net_ids() {
  python3 -I -c 'import json, sys
print("\n".join(n["id"] for n in json.loads(sys.argv[1])["data"] if n.get("name") == sys.argv[2]))' "$1" "$2"
}

# find_net -> sets $net_name and $nwid: the committed network, found by the definition's name; else dies.
find_net() {
  local nets ids
  net_name=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["name"])' "$def_file" 2>/dev/null) \
    || die "can't read the network name from $def_file"
  nets=$(zt_api GET /unstable/controller/network) || exit 1
  ids=$(net_ids "$nets" "$net_name")
  [[ -n $ids ]] || die "network $net_name: not on the controller (create it: make zt HOST=$server CMD=apply)"
  [[ $ids != *$'\n'* ]] \
    || die "network $net_name: $(wc -l <<<"$ids") networks have that name: $(paste -sd' ' <<<"$ids"). Refusing to guess."
  nwid=$ids
}

case $cmd in
  members)
    find_net
    st=$(zt_api GET /status) || exit 1
    members=$(zt_api GET "/unstable/controller/network/$nwid/member") || exit 1
    peers=$(zt_api GET /peer) || exit 1
    python3 -I - "$server" "$net_name" "$nwid" "$st" "$members" "$peers" <<'PY'
import json, sys, time
server, name, nwid = sys.argv[1:4]
st, members, peers = json.loads(sys.argv[4]), json.loads(sys.argv[5])["data"], json.loads(sys.argv[6])
now = st.get("clock") or time.time() * 1000  # the controller's clock (ms): last seen doesn't depend on the laptop's
peer = {p["address"]: p for p in peers}

def waiting(m):  # joined and never approved (a deauthorized member is not waiting)
    return not m.get("authorized") and not m.get("lastDeauthorizedTime")

def seen(m):  # online = in the controller's peer table; last seen = newest packet on a direct path
    p = peer.get(m["address"])
    if p is None:
        return "offline"
    last = max((x.get("lastReceive") or 0 for x in p.get("paths") or []), default=0)
    if not last:
        return "online (relayed)"
    ago = max(0, int((now - last) / 1000))
    return "online, " + (f"{ago}s" if ago < 60 else f"{ago // 60}m" if ago < 3600 else f"{ago // 3600}h") + " ago"

if not members:
    print(f"network {name} ({nwid}): no members yet (players join its ID, then: authorize <device-id> <person>-<device>)")
    sys.exit()
n_wait = sum(map(waiting, members))
print(f"network {name} ({nwid}): {len(members)} members, {n_wait} waiting for approval")
fmt = "{:1} {:<16} {:<10}  {:<15} {:<18} {}"
print(fmt.format("", "NAME", "DEVICE", "IP", "APPROVED", "LAST SEEN"))
for m in sorted(members, key=lambda m: (not waiting(m), m.get("name") or "", m["address"])):
    approved = "WAITING" if waiting(m) else "yes" if m.get("authorized") else "no (deauthorized)"
    print(fmt.format("!" if waiting(m) else "", m.get("name") or "(no name)", m["address"],
                     ",".join(m.get("ipAssignments") or []) or "-", approved, seen(m)))
if n_wait:
    print(f'! {n_wait} waiting for approval: make zt HOST={server} CMD="authorize <device-id> <person>-<device>"')
PY
    ;;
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
    # The committed network: its ID and how many members are online (members, then the peer table).
    name=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["name"])' "$def_file" 2>/dev/null) \
      || die "can't read the network name from $def_file"
    ids=$(net_ids "$nets" "$name")
    if [[ -z $ids ]]; then
      echo "network $name: not on the controller (create it: make zt HOST=$server CMD=apply)"
    elif [[ $ids == *$'\n'* ]]; then
      die "network $name: $(wc -l <<<"$ids") networks have that name: $(paste -sd' ' <<<"$ids")"
    else
      members=$(zt_api GET "/unstable/controller/network/$ids/member") || exit 1
      peers=$(zt_api GET /peer) || exit 1
      python3 -I - "$name" "$ids" "$members" "$peers" <<'PY'
import json, sys
name, nwid, members, peers = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])["data"], json.loads(sys.argv[4])
up = {p["address"] for p in peers}
print(f"network {name}: {nwid}, {sum(m['address'] in up for m in members)} of {len(members)} members online")
PY
    fi
    ;;
  apply)
    nets=$(zt_api GET /unstable/controller/network) || exit 1
    name=$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1])["name"])' "$body")
    ids=$(net_ids "$nets" "$name")
    if [[ -z $ids ]]; then
      addr=$(zt_api GET /status | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["address"])') || exit 1
      # <controller address>______: the controller picks a free network ID under its own address.
      new=$(zt_api POST "/controller/network/${addr}______" "$body") || exit 1
      id=$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1])["id"])' "$new")
      echo "created network $name: $id (make zt CMD=status shows it; give players this ID)"
    elif [[ $ids == *$'\n'* ]]; then
      die "$(wc -l <<<"$ids") networks named $name on the controller: $(paste -sd' ' <<<"$ids"). Refusing to guess; delete the extra one(s) with the controller API."
    else
      before=$(python3 -I -c 'import json, sys
print(next(n.get("revision") for n in json.loads(sys.argv[1])["data"] if n["id"] == sys.argv[2]))' "$nets" "$ids")
      after=$(zt_api POST "/controller/network/$ids" "$body" \
        | python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("revision"))') || exit 1
      if [[ $before == "$after" ]]; then
        echo "network $name ($ids) already matches $def_file"
      else
        echo "updated network $name ($ids): revision $before -> $after"
      fi
    fi
    ;;
  authorize|deauthorize|rename|remove)
    id=${cmd_args[0]} new_name=${cmd_args[1]:-}
    find_net
    # Only an existing member: the controller would create one on a POST to an unknown ID.
    members=$(zt_api GET "/unstable/controller/network/$nwid/member") || exit 1
    old_name=$(python3 -I -c 'import json, sys
m = [m for m in json.loads(sys.argv[1])["data"] if m["address"] == sys.argv[2]]
print(m[0].get("name") or "(no name)" if m else "")' "$members" "$id")
    [[ -n $old_name ]] || die "$id is not a member of network $net_name: the device joins first (zerotier-cli join $nwid), then shows up in make zt HOST=$server CMD=members"
    path=/controller/network/$nwid/member/$id
    case $cmd in
      authorize)
        zt_api POST "$path" "$(printf '{"authorized":true,"name":"%s"}' "$new_name")" >/dev/null || exit 1
        echo "authorized $new_name ($id) on network $net_name: it gets its IP when the device next checks in (within a minute)" ;;
      deauthorize)
        zt_api POST "$path" '{"authorized":false}' >/dev/null || exit 1
        echo "deauthorized $old_name ($id) on network $net_name: it stays listed; authorize it again to let it back in" ;;
      rename)
        zt_api POST "$path" "$(printf '{"name":"%s"}' "$new_name")" >/dev/null || exit 1
        echo "renamed $id on network $net_name: $old_name -> $new_name" ;;
      remove)
        zt_api DELETE "$path" >/dev/null || exit 1
        echo "removed $old_name ($id) from network $net_name"
        echo "note: if that device is still joined it comes back within a minute, waiting for approval. To cut it off, use deauthorize; to forget it, run zerotier-cli leave $nwid on the device first." ;;
    esac
    ;;
esac
