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
  # Its members: bbbbbbbbb1 and bbbbbbbbb3 are online (in the controller's peer table, next to a root server).
  printf '{"data":[{"id":"bbbbbbbbb1","address":"bbbbbbbbb1","authorized":true},{"id":"bbbbbbbbb2","address":"bbbbbbbbb2","authorized":true},{"id":"bbbbbbbbb3","address":"bbbbbbbbb3","authorized":false}],"meta":{"totalCount":3,"authorizedCount":2}}' \
    >"$sb/api/GET_unstable_controller_network_aaaaaaaaaa000001_member"
  printf '[{"address":"cccccccccc","role":"PLANET"},{"address":"bbbbbbbbb1","role":"LEAF"},{"address":"bbbbbbbbb3","role":"LEAF"}]' \
    >"$sb/api/GET_peer"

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
  # stdin (-H @-). Answers $STUB/api/<method>_<path with / as _>, else 404; that name + .400: a 400 with that body.
# $STUB/api.down: connection refused.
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
[[ -e $f.400 ]] && { cat "$f.400"; echo "curl: (22) The requested URL returned error: 400" >&2; exit 22; }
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
check "status shows the committed network's ID and how many of its members are online (in the peer table)" \
  eval 'says "network wc3: aaaaaaaaaa000001, 2 of 3 members online"'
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
check "status says the committed network isn't created yet, pointing to apply" \
  eval 'says "network wc3: not on the controller" && says "CMD=apply"'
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

# --- apply ----------------------------------------------------------------------------
# sent <method> <path>: the JSON body of the last such request the controller got
sent() { awk -v m="$1" -v p="$2" '$1 == m && $2 == p {b = substr($0, length(m p) + 3)} END {print b}' "$sb/api.log"; }
# body_is_the_definition <body>: the body is exactly the committed definition, and carries the network and rules
# of issue #15: a private 10.x pool inside its route (the range itself is only in network.json), and the rules
# as the official compiler output them for 1.14.2 (literals here).
body_is_the_definition() {
  python3 -I - "$1" "$sb/repo/servers/fun-gru1/apps/zerotier/network.json" <<'PY'
import ipaddress, json, sys
b = json.loads(sys.argv[1]); d = json.load(open(sys.argv[2]))
assert b == d, "body differs from network.json"
assert b["name"] == "wc3" and b["private"] is True and b["enableBroadcast"] is True
assert b["v4AssignMode"] == {"zt": True}
[pool], [route] = b["ipAssignmentPools"], b["routes"]
net = ipaddress.ip_network(route["target"])
assert route["via"] is None and net.subnet_of(ipaddress.ip_network("10.0.0.0/8"))
assert ipaddress.ip_address(pool["ipRangeStart"]) in net and ipaddress.ip_address(pool["ipRangeEnd"]) in net
r = b["rules"]

def accepts(proto, port):  # index of "accept ipprotocol <proto> and <dport|sport> 6112"
    m = {"type": "MATCH_IP_PROTOCOL", "not": False, "or": False, "ipProtocol": proto}
    p = {"type": port, "not": False, "or": False, "start": 6112, "end": 6112}
    return next(i for i in range(len(r) - 2) if r[i:i + 3] == [m, p, {"type": "ACTION_ACCEPT"}])

assert r[:3] == [{"type": "MATCH_ETHERTYPE", "not": True, "or": False, "etherType": 2048},
                 {"type": "MATCH_ETHERTYPE", "not": True, "or": False, "etherType": 2054},
                 {"type": "ACTION_DROP"}]
assert r[-1] == {"type": "ACTION_DROP"}
for proto in (6, 17):
    for port in ("MATCH_IP_DEST_PORT_RANGE", "MATCH_IP_SOURCE_PORT_RANGE"):
        accepts(proto, port)
# A new TCP connection (SYN without ACK) to any port but 6112 is dropped before the TCP sport 6112 accept: a
# player can't reach another port (SMB, RDP) by binding source port 6112.
syn = [{"type": "MATCH_CHARACTERISTICS", "not": False, "or": False, "mask": "0000000000000002"},
       {"type": "MATCH_CHARACTERISTICS", "not": True, "or": False, "mask": "0000000000000010"},
       {"type": "ACTION_DROP"}]
i = next(i for i in range(len(r) - 2) if r[i:i + 3] == syn)
assert accepts(6, "MATCH_IP_DEST_PORT_RANGE") < i < accepts(6, "MATCH_IP_SOURCE_PORT_RANGE")
assert {"type": "MATCH_IP_PROTOCOL", "not": False, "or": False, "ipProtocol": 1} in r
assert {"type": "MATCH_ETHERTYPE", "not": False, "or": False, "etherType": 2054} in r
assert len(r) == 23
PY
}

new_sandbox
printf '{"data":[],"meta":{"networkCount":0}}' >"$sb/api/GET_unstable_controller_network"
printf '{"id":"aaaaaaaaaa000002","name":"wc3","revision":1}' >"$sb/api/POST_controller_network_aaaaaaaaaa______"
run fun-gru1 apply
check "apply creates the network when the controller has none with that name, and prints its ID" \
  eval 'succeeded && says "created" && says "aaaaaaaaaa000002" && grep -q "^POST /controller/network/aaaaaaaaaa______ " "$sb/api.log"'
check "apply creates it from the committed definition: name, private, 10.x pool and route, rules" \
  eval 'body_is_the_definition "$(sent POST /controller/network/aaaaaaaaaa______)"'
rm -rf "$sb"

new_sandbox
printf '{"id":"aaaaaaaaaa000001","name":"wc3","revision":5}' >"$sb/api/POST_controller_network_aaaaaaaaaa000001"
run fun-gru1 apply
check "apply updates the network found by name, by its ID, and creates nothing" \
  eval 'succeeded && says "updated" && says "aaaaaaaaaa000001" && ! grep -q "______" "$sb/api.log"'
check "apply updates it with the committed definition" \
  eval 'body_is_the_definition "$(sent POST /controller/network/aaaaaaaaaa000001)"'
rm -rf "$sb"

new_sandbox
printf '{"data":[{"id":"aaaaaaaaaa000001","name":"wc3","revision":4}],"meta":{"networkCount":1}}' \
  >"$sb/api/GET_unstable_controller_network"
printf '{"id":"aaaaaaaaaa000001","name":"wc3","revision":4}' >"$sb/api/POST_controller_network_aaaaaaaaaa000001"
run fun-gru1 apply
check "apply when the network already matches says so (the controller kept its revision)" \
  eval 'succeeded && says "already matches" && ! says "updated"'
rm -rf "$sb"

new_sandbox
printf '{"data":[{"id":"aaaaaaaaaa000001","name":"wc3"},{"id":"aaaaaaaaaa000003","name":"wc3"}],"meta":{"networkCount":2}}' \
  >"$sb/api/GET_unstable_controller_network"
run fun-gru1 apply
check "apply refuses when more than one network has the name, and changes nothing" \
  eval 'refused && says "2 networks named wc3" && says "aaaaaaaaaa000003" && ! grep -q "^POST" "$sb/api.log"'
rm -rf "$sb"

# The controller refuses the definition (e.g. a rule type it doesn't know): its error is shown, nothing else.
new_sandbox
printf '{"error":"invalid rule type FOO"}' >"$sb/api/POST_controller_network_aaaaaaaaaa000001.400"
run fun-gru1 apply
check "apply shows the controller's error when it refuses an update, and fails" \
  eval 'refused && says "invalid rule type FOO" && ! says "Traceback|updated|already matches"'
rm -rf "$sb"

new_sandbox
printf '{"data":[],"meta":{"networkCount":0}}' >"$sb/api/GET_unstable_controller_network"
printf '{"error":"invalid rule type FOO"}' >"$sb/api/POST_controller_network_aaaaaaaaaa______.400"
run fun-gru1 apply
check "apply shows the controller's error when it refuses to create the network, and fails" \
  eval 'refused && says "invalid rule type FOO" && ! says "Traceback|created"'
rm -rf "$sb"

new_sandbox
touch "$sb/api.down"
run fun-gru1 apply
check "apply with the controller down fails and posts nothing" \
  eval 'refused && says "controller: down" && ! grep -qs "^POST" "$sb/api.log"'
rm -rf "$sb"

new_sandbox
printf '{"name":' >"$sb/repo/servers/fun-gru1/apps/zerotier/network.json"
run fun-gru1 apply
check "apply refuses a broken definition before any SSH" eval 'refused && says "network.json" && no_ssh'
rm -rf "$sb"

# --- member commands: validation --------------------------------------------------------
# Device IDs are 10 hex characters, names <person>-<device> in lowercase [a-z0-9-]; checked before AWS or SSH.
new_sandbox
for bad in "authorize bbbbbbbbb3" "authorize bbbbbbbbb3 joao-pc extra" "deauthorize" "rename bbbbbbbbb1" "remove" \
           "members extra"; do
  # shellcheck disable=SC2086  # word splitting wanted: the subcommand and its arguments
  run fun-gru1 $bad
  check "'$bad' (wrong number of arguments) prints usage, before any AWS or SSH" \
    eval 'refused && usage && no_ssh && [[ ! -e $sb/aws.log ]]'
done
for bad in "authorize bbbbbbbbb joao-pc" "authorize bbbbbbbbb3x joao-pc" "deauthorize gggggggggg" \
           "rename bbbbbbbbb; joao-pc" "remove ../bbbbbbb"; do
  # shellcheck disable=SC2086
  run fun-gru1 $bad
  check "'$bad' refuses the device ID before any AWS or SSH" \
    eval 'refused && says "device ID" && says "10 hex" && no_ssh && [[ ! -e $sb/aws.log ]]'
done
for bad in "joao" "Joao-pc" "joao_pc" "joao-" "-pc" "joao--pc" "joao-pc;rm" "joão-pc"; do
  for sub in authorize rename; do
    run fun-gru1 "$sub" bbbbbbbbb3 "$bad"
    check "'$sub bbbbbbbbb3 $bad' refuses the name before any AWS or SSH" \
      eval 'refused && says "<person>-<device>" && no_ssh && [[ ! -e $sb/aws.log ]]'
  done
done
rm -rf "$sb"

# --- members --------------------------------------------------------------------------
# A network with: davi-desktop online (direct path, last packet 5 s before the controller's clock), joao-pc approved
# but offline, a device that just joined and waits for approval (no name, reaches the controller only by relay),
# and maria-pc, deauthorized.
members_world() {
  printf '{"address":"aaaaaaaaaa","online":true,"version":"1.14.2","clock":1800000000000}' >"$sb/api/GET_status"
  printf '{"data":[
    {"id":"bbbbbbbbb2","address":"bbbbbbbbb2","name":"joao-pc","authorized":true,"ipAssignments":["10.147.29.12"],"lastDeauthorizedTime":0},
    {"id":"bbbbbbbbb4","address":"bbbbbbbbb4","name":"maria-pc","authorized":false,"ipAssignments":["10.147.29.14"],"lastDeauthorizedTime":1700000000000},
    {"id":"bbbbbbbbb1","address":"bbbbbbbbb1","name":"davi-desktop","authorized":true,"ipAssignments":["10.147.29.11"],"lastDeauthorizedTime":0},
    {"id":"bbbbbbbbb3","address":"bbbbbbbbb3","authorized":false,"ipAssignments":[],"lastDeauthorizedTime":0}
  ],"meta":{"totalCount":4,"authorizedCount":2}}' >"$sb/api/GET_unstable_controller_network_aaaaaaaaaa000001_member"
  printf '[{"address":"cccccccccc","role":"PLANET","paths":[{"lastReceive":1799999999000}]},
    {"address":"bbbbbbbbb1","role":"LEAF","paths":[{"lastReceive":1799999990000},{"lastReceive":1799999995000}]},
    {"address":"bbbbbbbbb3","role":"LEAF","paths":[]}]' >"$sb/api/GET_peer"
}
row() { grep -qE -- "$1" <<<"$out"; }  # row <regex>: some output line matches it

new_sandbox
members_world
run fun-gru1 members
check "members heads the list with the network's name, ID, member count and how many wait for approval" \
  eval 'succeeded && says "network wc3 \(aaaaaaaaaa000001\): 4 members, 1 waiting for approval"'
check "members shows name, device ID, ZeroTier IP, approved and last seen (online, from its newest path)" \
  eval 'row "davi-desktop +bbbbbbbbb1 +10\.147\.29\.11 +yes +online, 5s ago"'
check "members shows an approved member that isn't in the peer table as offline" \
  eval 'row "joao-pc +bbbbbbbbb2 +10\.147\.29\.12 +yes +offline"'
check "members flags a member waiting for approval: marked row, listed first, no name or IP yet, relayed" \
  eval 'row "^! +\(no name\) +bbbbbbbbb3 +- +WAITING +online \(relayed\)" && [[ $(grep -m1 "bbbbbbbbb[0-9]" <<<"$out") == *bbbbbbbbb3* ]]'
check "members says how to approve a waiting member" \
  eval 'says "waiting for approval: make zt HOST=fun-gru1 CMD=\"authorize <device-id> <person>-<device>\""'
check "members shows a deauthorized member as not approved, without flagging it as waiting" \
  eval 'row "^  +maria-pc +bbbbbbbbb4 +10\.147\.29\.14 +no \(deauthorized\) +offline"'
check "members only reads (GETs) the API" eval '! grep -qv "^GET " "$sb/api.log"'
rm -rf "$sb"

new_sandbox
printf '{"data":[],"meta":{"totalCount":0,"authorizedCount":0}}' >"$sb/api/GET_unstable_controller_network_aaaaaaaaaa000001_member"
run fun-gru1 members
check "members of an empty network says there are none yet" eval 'succeeded && says "no members yet"'
rm -rf "$sb"

new_sandbox
printf '{"data":[],"meta":{"networkCount":0}}' >"$sb/api/GET_unstable_controller_network"
run fun-gru1 members
check "members when the committed network isn't on the controller fails, pointing to apply" \
  eval 'refused && says "network wc3: not on the controller" && says "CMD=apply"'
rm -rf "$sb"

# --- authorize, deauthorize, rename, remove ----------------------------------------------
member_path=/controller/network/aaaaaaaaaa000001/member
# answers <method> <id>: the controller answers that request on member <id> with a member object
answers() { printf '{"id":"%s","address":"%s","authorized":true,"name":"joao-pc"}' "$2" "$2" >"$sb/api/${1}${member_path//\//_}_$2"; }
body_is() { python3 -I -c 'import json, sys; assert json.loads(sys.argv[1]) == json.loads(sys.argv[2])' "$1" "$2"; }
changed() { grep -qsE '^(POST|DELETE) ' "$sb/api.log"; }

new_sandbox
answers POST bbbbbbbbb3
run fun-gru1 authorize bbbbbbbbb3 joao-pc
check "authorize POSTs authorized=true and the name to the member, in the network found by name" \
  eval 'succeeded && body_is "$(sent POST $member_path/bbbbbbbbb3)" "{\"authorized\":true,\"name\":\"joao-pc\"}"'
check "authorize says who was approved" eval 'says "authorized joao-pc \(bbbbbbbbb3\)"'
rm -rf "$sb"

new_sandbox
answers POST bbbbbbbbb1
run fun-gru1 deauthorize bbbbbbbbb1
check "deauthorize POSTs only authorized=false (the member keeps its name and IP)" \
  eval 'succeeded && body_is "$(sent POST $member_path/bbbbbbbbb1)" "{\"authorized\":false}" && says "deauthorized"'
rm -rf "$sb"

new_sandbox
answers POST bbbbbbbbb1
run fun-gru1 rename bbbbbbbbb1 joao-pc
check "rename POSTs only the new name" \
  eval 'succeeded && body_is "$(sent POST $member_path/bbbbbbbbb1)" "{\"name\":\"joao-pc\"}" && says "renamed"'
rm -rf "$sb"

new_sandbox
answers DELETE bbbbbbbbb2
run fun-gru1 remove bbbbbbbbb2
check "remove DELETEs the member, with no body" \
  eval 'succeeded && grep -qx "DELETE $member_path/bbbbbbbbb2 " "$sb/api.log" && says "removed"'
check "remove warns that a still-joined device comes back waiting, and suggests deauthorize" \
  eval 'says "comes back" && says "waiting for approval" && says "deauthorize" && says "zerotier-cli leave aaaaaaaaaa000001"'
rm -rf "$sb"

# The controller would create a member on a POST to an unknown ID: refuse instead, changing nothing.
for c in "authorize bbbbbbbbbf joao-pc" "deauthorize bbbbbbbbbf" "rename bbbbbbbbbf joao-pc" "remove bbbbbbbbbf"; do
  new_sandbox
  # shellcheck disable=SC2086
  run fun-gru1 $c
  check "'$c' of a device that isn't a member refuses and changes nothing" \
    eval 'refused && says "bbbbbbbbbf is not a member of network wc3" && ! changed'
  rm -rf "$sb"
done

new_sandbox
printf '{"data":[],"meta":{"networkCount":0}}' >"$sb/api/GET_unstable_controller_network"
run fun-gru1 authorize bbbbbbbbb3 joao-pc
check "authorize when the committed network isn't on the controller fails, pointing to apply" \
  eval 'refused && says "not on the controller" && says "CMD=apply" && ! changed'
rm -rf "$sb"

((fail)) && exit 1
echo "✓ zerotier tests passed"
