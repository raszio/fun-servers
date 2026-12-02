#!/usr/bin/env bash
# scripts/zerotier-rules.sh <server> -> recompiles the flow rules in servers/<server>/apps/zerotier/network.json:
#   writes `rules` from `rulesSource` with ZeroTier's official rule compiler (tag 1.14.2, its two files checked
#   by sha256, run with no network in a node image pinned by digest; needs docker and curl), and records the pair
#   in rules.sha256 next to it.
# scripts/zerotier-rules.sh --check <network.json> -> fails unless its rulesSource and rules are the pair recorded
#   in rules.sha256 (none needed if it has neither). Run by check-repo.sh: CI needs no node or docker.
# Why a record and not a compile in CI: the controller enforces only `rules`, the readable `rulesSource` is text
# for people, and nothing else ties the two. The record is written only here, right after a compile, so editing
# one without recompiling (or `rules` by hand) fails `make lint`.
source "$(dirname "$0")/lib.sh"
need python3

COMPILER=https://raw.githubusercontent.com/zerotier/ZeroTierOne/1.14.2/rule-compiler
COMPILER_SHA256="0f643f8a91a8ea0c2351aaa83aa57279b5d9e9fb28c2bc54448bf7f8522cbf2c  cli.js
f589412b44e382d5a8e32c553af62628d8199992dceedbc7507ea8e8e423fa62  rule-compiler.js"
NODE=node:22-alpine@sha256:1314fb30ec37592d5845e5a160d522c0e680972aa534549940b8d73bde88481a

# stamp <network.json> -> sha256 of its rulesSource and rules (compact JSON), or nothing if it has neither.
stamp() {
  python3 -I -c 'import hashlib, json, sys
d = json.load(open(sys.argv[1]))
if "rules" in d or "rulesSource" in d:
    pair = json.dumps([d.get("rulesSource"), d.get("rules")], separators=(",", ":"))
    print(hashlib.sha256(pair.encode()).hexdigest())' "$1"
}

if [[ ${1:-} == --check ]]; then
  [[ -n ${2:-} ]] || die "usage: scripts/zerotier-rules.sh <server> | --check <network.json>"
  want=$(stamp "$2") || die "$2: not JSON"
  [[ -z $want ]] && exit 0
  record=$(dirname "$2")/rules.sha256
  [[ $(cat "$record" 2>/dev/null) == "$want" ]] \
    || die "$2: rules and rulesSource don't match $record (edit rulesSource, then: scripts/zerotier-rules.sh <server>)"
  exit 0
fi

[[ $# -eq 1 && $1 != -* ]] || die "usage: scripts/zerotier-rules.sh <server> | --check <network.json>"
def=servers/$1/apps/zerotier/network.json
[[ -f $def ]] || die "no network definition: $def"
need docker curl sha256sum
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for f in cli.js rule-compiler.js; do curl -fsSL -o "$tmp/$f" "$COMPILER/$f"; done
(cd "$tmp" && sha256sum --quiet -c <<<"$COMPILER_SHA256") || die "the rule compiler's files changed upstream"
python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["rulesSource"], end="")' "$def" >"$tmp/net.rules"
docker run --rm --network none -v "$tmp:/rc:ro" -w /rc "$NODE" node cli.js net.rules >"$tmp/out.json"
# network.json keeps its layout: one top-level key per line, rules one per line.
python3 -I - "$def" "$tmp/out.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["rules"] = json.load(open(sys.argv[2]))["config"]["rules"]
lines = [f"  {json.dumps(k)}: {json.dumps(v)}" for k, v in d.items() if k != "rules"]
lines.append('  "rules": [\n' + ",\n".join(f"    {json.dumps(r)}" for r in d["rules"]) + "\n  ]")
open(sys.argv[1], "w").write("{\n" + ",\n".join(lines) + "\n}\n")
PY
stamp "$def" >"$(dirname "$def")/rules.sha256"
echo "compiled $(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["rules"]))' "$def") rules into $def; recorded in $(dirname "$def")/rules.sha256"
