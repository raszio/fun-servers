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
  status|members|apply) need_args 0 ;;
  authorize|rename) need_args 2; check_id "${cmd_args[0]}"; check_name "${cmd_args[1]}" ;;
  deauthorize|remove) need_args 1; check_id "${cmd_args[0]}" ;;
  *) die "unknown command $cmd. $usage" ;;
esac
# The committed definition, read once for every command: $net_name (how the network is found on the controller)
# and $body (the definition compact, one argument with no newlines, what apply POSTs). Refused before any SSH.
[[ -f $def_file ]] || die "no network definition: $def_file"
def=$(python3 -I -c 'import json, sys
d = json.load(open(sys.argv[1]))
assert isinstance(d, dict) and isinstance(d.get("name"), str) and d["name"], "no \"name\""
print(d["name"]); print(json.dumps(d, separators=(",", ":")))' "$def_file" 2>&1) \
  || die "$def_file is not a valid network definition: ${def##*$'\n'}"
net_name=${def%%$'\n'*} body=${def#*$'\n'}
if [[ $cmd == apply && -n $(git status --porcelain -- "$def_file" 2>/dev/null) ]]; then
  warn "$def_file has uncommitted changes: applying them anyway"
fi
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
curl_args=(-sS --fail-with-body -X "$2" -H @-)
[[ -z $4 ]] || curl_args+=(-H "Content-Type: application/json" --data-binary "$4")
printf "X-ZT1-Auth: %s\n" "$token" | curl "${curl_args[@]}" "http://127.0.0.1:9993$3"'

# zt_api <method> <path> [JSON body] -> the controller API's answer on stdout, e.g. zt_api GET /status.
#   Runs on the Server over SSH: the API only answers on the Server's loopback. On failure prints nothing on
#   stdout, says why on stderr (for an HTTP error, the controller's own answer) and returns the exit code: 255
#   SSH failed, 3 no token yet, 7 controller down, 22 HTTP error. The arguments are %q-quoted for the Server's
#   login shell (bash on Amazon Linux), so a JSON body with quotes and spaces arrives as one argument.
zt_api() {
  local answer rc=0
  answer=$(ssh -n -o ConnectTimeout=10 "$target" \
    "$(printf 'bash -c %q zt-api %q %q %q %q' "$ZT_REMOTE" "$state" "$1" "$2" "${3:-}")") || rc=$?
  case $rc in
    0) printf '%s\n' "$answer" ;;
    3) ;;  # the Server already said why
    255) printf '✗ SSH to %s failed\n' "$host" >&2 ;;
    7) printf '✗ controller: down (its API does not answer on %s; is the zerotier App up? make status HOST=%s)\n' \
         "$host" "$server" >&2 ;;
    22) printf '✗ the controller refused %s %s: %s\n' "$1" "$2" "$answer" >&2 ;;
    *) printf '✗ controller API %s %s failed (curl exit %s)\n' "$1" "$2" "$rc" >&2 ;;
  esac
  return "$rc"
}

# json <python expression> <JSON> [args...] -> the expression's value, with the JSON parsed as j and the extra
#   arguments in sys.argv[3:], e.g. json 'j["id"]' "$created"
json() { python3 -I -c 'import json, sys; j = json.loads(sys.argv[2]); print(eval(sys.argv[1]))' "$@"; }

# find_net -> sets $nets (the controller's networks) and $nwid: the ID of the network named $net_name, empty if
#   there is none. Dies if several have that name: which one players joined can't be guessed.
find_net() {
  local ids
  nets=$(zt_api GET /unstable/controller/network) || exit 1
  ids=$(json '"\n".join(n["id"] for n in j["data"] if n.get("name") == sys.argv[3])' "$nets" "$net_name")
  [[ $ids != *$'\n'* ]] || die "$(wc -l <<<"$ids") networks named $net_name on the controller: $(paste -sd' ' <<<"$ids")." \
    "Refusing to guess; delete the extra one(s) with the controller API."
  nwid=$ids
}
# need_net -> find_net, and dies if the network isn't there.
need_net() {
  find_net
  [[ -n $nwid ]] || die "network $net_name: not on the controller (create it: make zt HOST=$server CMD=apply)"
}

# MEMBERS_PY <server> <net name> <nwid> <status> <members> <peers> <summary|table>: the network's members, with
#   one definition of online for both views: the member's address is in the controller's peer table (members
#   check in every 60 s, a peer is dropped ~8 min after it goes quiet).
MEMBERS_PY='import json, sys, time
server, name, nwid, mode = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[7]
status, members, peers = json.loads(sys.argv[4]), json.loads(sys.argv[5])["data"], json.loads(sys.argv[6])
now = status.get("clock") or time.time() * 1000  # the controller clock (ms): last seen does not use the laptop
peer = {p["address"]: p for p in peers}

def online(m):
    return m["address"] in peer

def waiting(m):  # joined and never approved (a deauthorized member is not waiting)
    return not m.get("authorized") and not m.get("lastDeauthorizedTime")

def seen(m):  # last seen = newest packet on a direct path
    if not online(m):
        return "offline"
    last = max((x.get("lastReceive") or 0 for x in peer[m["address"]].get("paths") or []), default=0)
    if not last:
        return "online (relayed)"
    ago = max(0, int((now - last) / 1000))
    return "online, " + (f"{ago}s" if ago < 60 else f"{ago // 60}m" if ago < 3600 else f"{ago // 3600}h") + " ago"

if mode == "summary":
    print(f"network {name}: {nwid}, {sum(map(online, members))} of {len(members)} members online")
    sys.exit()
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
    print(f"! {n_wait} waiting for approval: make zt HOST={server} CMD=\"authorize <device-id> <person>-<device>\"")'

# show_members <summary|table> -> the members of network $nwid (MEMBERS_PY), from three API reads.
show_members() {
  local status members peers
  status=$(zt_api GET /status) || exit 1
  members=$(zt_api GET "/unstable/controller/network/$nwid/member") || exit 1
  peers=$(zt_api GET /peer) || exit 1
  python3 -I -c "$MEMBERS_PY" "$server" "$net_name" "$nwid" "$status" "$members" "$peers" "$1"
}

case $cmd in
  status)
    status=$(zt_api GET /status) || exit 1
    find_net
    python3 -I - "$status" "$nets" <<'PY'
import json, sys
status, nets = (json.loads(a) for a in sys.argv[1:])
reach = "online" if status.get("online") else "OFFLINE: it can't reach ZeroTier's roots (UDP 9993 open?)"
print(f"controller: up (address {status['address']}, version {status['version']}, {reach})")
if not nets["data"]:
    print("no networks yet")
for n in nets["data"]:
    m = n.get("meta", {})
    print(f"  {n['id']}  {n.get('name') or '(no name)':<12} "
          f"{m.get('authorizedMemberCount', '?')}/{m.get('totalMemberCount', '?')} members authorized")
PY
    if [[ -z $nwid ]]; then
      echo "network $net_name: not on the controller (create it: make zt HOST=$server CMD=apply)"
    else
      show_members summary
    fi
    ;;
  members)
    need_net
    show_members table
    ;;
  apply)
    find_net
    if [[ -z $nwid ]]; then
      status=$(zt_api GET /status) || exit 1
      # <controller address>______: the controller picks a free network ID under its own address.
      created=$(zt_api POST "/controller/network/$(json 'j["address"]' "$status")______" "$body") || exit 1
      echo "created network $net_name: $(json 'j["id"]' "$created") (make zt CMD=status shows it; give players this ID)"
    else
      before=$(json 'next(n.get("revision") for n in j["data"] if n["id"] == sys.argv[3])' "$nets" "$nwid")
      updated=$(zt_api POST "/controller/network/$nwid" "$body") || exit 1
      after=$(json 'j.get("revision")' "$updated")
      if [[ $before == "$after" ]]; then
        echo "network $net_name ($nwid) already matches $def_file"
      else
        echo "updated network $net_name ($nwid): revision $before -> $after"
      fi
    fi
    ;;
  authorize|deauthorize|rename|remove)
    id=${cmd_args[0]} new_name=${cmd_args[1]:-}
    need_net
    # Only an existing member: the controller would create one on a POST to an unknown ID.
    members=$(zt_api GET "/unstable/controller/network/$nwid/member") || exit 1
    old_name=$(json '"".join(m.get("name") or "(no name)" for m in j["data"] if m["address"] == sys.argv[3])' \
      "$members" "$id")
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
