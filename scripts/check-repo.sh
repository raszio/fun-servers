#!/usr/bin/env bash
# scripts/check-repo.sh -> repo invariants. Run by CI and by `make lint`.
# This repo is PUBLIC: besides encryption, it refuses identifiers that must stay out of it.
set -uo pipefail
shopt -s nullglob
cd "$(git rev-parse --show-toplevel)" || exit 1
fail=0
err() { echo "✗ $*"; fail=1; }

# 1. Every *.sops.env is actually encrypted
while IFS= read -r f; do
  grep -q '^sops_mac=ENC\[' "$f" || err "$f is not SOPS-encrypted"
  # every value encrypted: catches a value typed into the file with a plain editor instead of `sops`
  bad=$(grep -vE '^(sops_|#|$)' "$f" | grep -vE '^[A-Za-z_][A-Za-z0-9_]*=ENC\[' | cut -d= -f1 | paste -sd, -)
  [[ -z $bad ]] || err "$f has plaintext value(s) for: $bad (edit with: sops $f)"
done < <(git ls-files '*.sops.env')

# 2. No plaintext env files tracked
while IFS= read -r f; do
  case $f in
    *.sops.env) ;;
    *) err "$f: plaintext .env tracked; encrypt it as *.sops.env" ;;
  esac
done < <(git ls-files '*.env' '.env.*' '*/.env.*')

# 3. No AWS account or instance IDs anywhere (fixtures for this script excepted)
while IFS= read -r hit; do
  err "${hit%%:*}: AWS account/instance ID in a public repo (keep it in your AWS CLI profile or the Operator's notes)"
done < <(git grep -n -I -E 'arn:aws[a-z-]*:[^:]*:[^:]*:[0-9]{12}|(^|[^A-Za-z0-9-])i-[0-9a-f]{8}([0-9a-f]{9})?([^0-9a-f]|$)|account[_-]?id:?[[:space:]]*"?[0-9]{12}' -- . ':!scripts/testdata/')

# 4. No IP addresses in Server declarations or Ansible (no fixed IP; SSH allowlist lives in AWS only)
#    A Dockerfile `ARG <NAME>_VERSION=a.b.c.d` is a release version (ReHLDS, Reunion...), not an IP.
#    A ZeroTier network definition (servers/**/network.json) holds its virtual LAN's private 10.x range: allowed
#    there, and only 10.x.
while IFS= read -r hit; do
  line=$(sed -E 's/^[^:]+:[0-9]+://' <<<"$hit")
  [[ ${hit%%:*} == servers/*/network.json ]] \
    && ! grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' <<<"$line" | grep -qvE '^10\.' && continue
  err "${hit%%:*}: IP address in a public repo ($(sed -E 's/^[^:]+:[0-9]+:[[:space:]]*//' <<<"$hit"))"
done < <(git grep -n -I -E '(^|[^0-9.])([0-9]{1,3}\.){3}[0-9]{1,3}' -- 'servers/' 'templates/' 'ansible/' \
  | grep -v -E '(^|[^0-9.])(0\.0\.0\.0|127\.0\.0\.1)([^0-9.]|$)' \
  | grep -v -E '^[^:]*Dockerfile:[0-9]+:[[:space:]]*ARG[[:space:]]+[A-Z0-9_]+_VERSION=[0-9.]+[[:space:]]*$')

# 5. App images pinned by digest: a Server rebuild must run exactly what was tested (issue #3).
#    FROM scratch (empty, nothing to pin) is fine, e.g. the last stage of a multi-stage build.
while IFS= read -r hit; do
  err "${hit%%:*}: image not pinned by digest ($(sed -E 's/^[^:]+:[0-9]+:[[:space:]]*//' <<<"$hit")); use name@sha256:..."
done < <(git grep -n -I -E '^[[:space:]]*(FROM|image:)[[:space:]]' -- 'servers/**/Dockerfile' 'servers/**/*compose*.yml' \
  | grep -v -E '@sha256:[0-9a-f]{64}' | grep -v -E ':[[:space:]]*FROM[[:space:]]+scratch([[:space:]]|$)')

# 6. ZeroTier flow rules are the compiler's output for their source: rules and rulesSource of every
#    servers/**/network.json match the pair recorded by scripts/zerotier-rules.sh (it explains why a record).
while IFS= read -r f; do
  msg=$(scripts/zerotier-rules.sh --check "$f" 2>&1) || err "${msg#✗ }"
done < <(git ls-files 'servers/**/network.json')

# 7. ZeroTier player scripts (servers/*/players/*zerotier*) keep the network ID as a placeholder: the Operator
#    renders a copy with the real ID outside the repo (docs/runbooks/zerotier.md).
while IFS= read -r f; do
  grep -q '__NETWORK_ID__' "$f" || err "$f: lost its __NETWORK_ID__ placeholder (a real network ID? keep it out of the repo)"
done < <(git ls-files 'servers/*/players/*zerotier*')

((fail)) && exit 1
echo "✓ repo checks passed"
