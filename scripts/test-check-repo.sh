#!/usr/bin/env bash
# scripts/test-check-repo.sh -> proves check-repo.sh rejects what it must. Run by CI and by `make lint`.
# Each case copies the tracked tree into a scratch git repo, plants one file, and runs check-repo.sh there.
set -uo pipefail
root=$(git rev-parse --show-toplevel) || exit 1
td=$root/scripts/testdata
fail=0

# run_case <name> <pass|fail> [<path in scratch repo> <fixture>]
run_case() {
  local name=$1 expect=$2 path=${3:-} src=${4:-} tmp rc
  tmp=$(mktemp -d)
  (cd "$root" && git ls-files -z | xargs -0 cp --parents -t "$tmp")
  git -C "$tmp" init -q
  if [[ -n $path ]]; then
    mkdir -p "$tmp/$(dirname "$path")"
    cp "$src" "$tmp/$path"
  fi
  git -C "$tmp" add -A
  [[ -z $path ]] || git -C "$tmp" add -f "$path"  # as if forced past .gitignore
  (cd "$tmp" && scripts/check-repo.sh >/dev/null 2>&1)
  rc=$?
  rm -rf "$tmp"
  if [[ ($expect == pass && $rc -eq 0) || ($expect == fail && $rc -ne 0) ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name (expected $expect, exit $rc)"
    fail=1
  fi
}

run_case "clean tree passes"                       pass
run_case "encrypted *.sops.env passes"             pass servers/fun-gru1/apps/x/secrets.sops.env "$td/encrypted.sops.env.fixture"
run_case "plaintext *.sops.env is rejected"       fail servers/fun-gru1/apps/x/secrets.sops.env "$td/plaintext.sops.env.fixture"
run_case "plaintext .env is rejected"              fail servers/fun-gru1/apps/x/secrets.env      "$td/plaintext.sops.env.fixture"
run_case ".env.example at root is rejected"        fail .env.example                             "$td/plaintext.sops.env.fixture"
run_case "IP address in servers/ is rejected"      fail servers/fun-gru1/notes.yml               "$td/ip.yml.fixture"
run_case "4-part version in an ARG *_VERSION passes" pass servers/fun-gru1/apps/x/Dockerfile      "$td/versioned.Dockerfile.fixture"
run_case "IP address in another Dockerfile ARG is rejected" fail servers/fun-gru1/apps/x/Dockerfile "$td/ip-arg.Dockerfile.fixture"
run_case "10.x addresses in a ZeroTier network.json pass" pass servers/fun-gru1/apps/x/network.json "$td/private-network.json.fixture"
run_case "a public IP in a ZeroTier network.json is rejected" fail servers/fun-gru1/apps/x/network.json "$td/public-ip-network.json.fixture"
run_case "10.x addresses elsewhere in servers/ are rejected" fail servers/fun-gru1/notes.json   "$td/private-network.json.fixture"
run_case "ZeroTier rules not compiled from rulesSource are rejected" fail servers/fun-gru1/apps/zerotier/network.json "$td/stale-rules-network.json.fixture"
run_case "ZeroTier rules with no compile record are rejected" fail servers/fun-gru1/apps/x/network.json "$td/stale-rules-network.json.fixture"
run_case "AWS instance ID in servers/ is rejected" fail servers/fun-gru1/notes.yml               "$td/instance-id.yml.fixture"
run_case "AWS account ID in servers/ is rejected"  fail servers/fun-gru1/notes.yml               "$td/account-id.yml.fixture"
run_case "Dockerfile FROM pinned by digest passes" pass servers/fun-gru1/apps/x/Dockerfile        "$td/pinned.Dockerfile.fixture"
run_case "multi-stage: pinned base, then FROM scratch passes" pass servers/fun-gru1/apps/x/Dockerfile "$td/multistage.Dockerfile.fixture"
run_case "Dockerfile FROM by tag is rejected"     fail servers/fun-gru1/apps/x/Dockerfile        "$td/unpinned.Dockerfile.fixture"
run_case "compose image by tag is rejected"        fail servers/fun-gru1/apps/x/compose.yml       "$td/unpinned.compose.yml.fixture"

((fail)) && exit 1
echo "✓ check-repo tests passed"
