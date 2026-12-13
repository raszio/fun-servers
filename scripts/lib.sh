#!/usr/bin/env bash
# scripts/lib.sh -> shared helpers for Operator scripts. Source it: source "$(dirname "$0")/lib.sh"
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

N8N_HINT="Start it (or refresh its DNS) with the Operator's n8n start form, then retry."
# Every AWS resource the scripts create is tagged project=fun-servers (+ server=<server> when it belongs to one
# Server), so fun costs can be told apart in the shared account (docs/adr/0002).
# shellcheck disable=SC2034  # used by the scripts/aws-*-setup.sh that source this
TAG_PROJECT=fun-servers
GROUP_VARS=ansible/group_vars/all.yml

log()  { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }
warn() { printf '!! %s\n' "$*" >&2; }
die()  { printf '✗ %s\n' "$*" >&2; exit 1; }
need() { local c; for c in "$@"; do command -v "$c" >/dev/null || die "missing tool: $c"; done; }

# yml_get <file> <key> -> top-level scalar from a flat YAML file
yml_get() {
  local v
  v=$(sed -n -E "s/^$2:[[:space:]]*\"?([^\"#[:space:]]+)\"?.*/\1/p" "$1" | head -n1)
  [[ -n $v ]] || die "$1 has no '$2:'"
  printf '%s\n' "$v"
}

# server_cfg <server> <key> -> top-level scalar from servers/<server>/server.yml
server_cfg() {
  [[ -f servers/$1/server.yml ]] || die "no such Server: servers/$1/server.yml"
  yml_get "servers/$1/server.yml" "$2"
}

# check_maps <app dir> <content dir> <content url> -> every map named in the App's mapcycle.txt or
#   maps.ini must be <content dir>/maps/<map>.bsp or be listed in the App's stock-maps.txt (maps the
#   image ships). Prints one line per missing map and fails if any is missing.
check_maps() {
  local app=$1 content=$2 url=$3 list m bad=0
  for list in mapcycle.txt maps.ini; do
    [[ -f $app/$list ]] || continue
    while read -r m; do
      [[ -f $content/maps/$m.bsp ]] && continue
      [[ -f $app/stock-maps.txt ]] && grep -qxF -- "$m" "$app/stock-maps.txt" && continue
      printf '✗ %s names map %s, but %s/maps/%s.bsp does not exist and it is not in stock-maps.txt\n' \
        "$list" "$m" "$url" "$m" >&2
      bad=1
    done < <(sed -E 's#(//|;).*##' "$app/$list" | awk 'NF {print $1}')
  done
  return "$bad"
}

# check_sounds <app dir> <content dir> <content url> -> every sound named in the App's AQS.ini
#   (addons/amxmodx/configs/AQS.ini: "... SOUNDS = a.wav , b.wav" and "SOUND = n REQUIREDKILLS k = a.wav"
#   lines) must be <content dir>/sound/<path>. AQS precaches them all at map load, so a missing one breaks
#   that sound for every player. Prints one line per missing sound and fails if any is missing.
check_sounds() {
  local app=$1 content=$2 url=$3 ini=$1/addons/amxmodx/configs/AQS.ini s bad=0
  [[ -f $ini ]] || return 0
  while read -r s; do
    [[ -f $content/sound/$s ]] && continue
    printf '✗ AQS.ini names sound %s, but %s/sound/%s does not exist\n' "$s" "$url" "$s" >&2
    bad=1
  done < <(sed -n -E 's/\r$//; /^(SOUND = [0-9]+ REQUIREDKILLS |[A-Z ]+SOUNDS[[:space:]]*=)/{s/.*=//; s/#.*//; s/,/\n/g; p}' "$ini" \
             | awk 'NF {print $1}' | sort -u)
  return "$bad"
}

# download_url <app dir> -> "<host> <path>" of the App's fastdl URL: sv_downloadurl in its server.cfg.template,
#   e.g. "http://cs16fastdl.davi.dev.br/cstrike/" -> "cs16fastdl.davi.dev.br /cstrike/".
download_url() {
  local url
  url=$(sed -n -E 's#^[[:space:]]*sv_downloadurl[[:space:]]+"?http://([^"[:space:]]+)"?.*#\1#p' "$1/server.cfg.template" 2>/dev/null | head -n1)
  [[ -n $url ]] || die "$1/server.cfg.template has no sv_downloadurl \"http://<host>/<path>/\""
  local host=${url%%/*} path=/${url#*/}
  [[ $url == */* ]] || path=/
  [[ $path == */ ]] || path=$path/
  printf '%s %s\n' "$host" "$path"
}

# Single source for these: ansible/group_vars/all.yml. Each dies if its key is missing.
apps_dir()       { yml_get "$GROUP_VARS" apps_dir; }        # where Apps live on every Server
backups_bucket() { yml_get "$GROUP_VARS" backups_bucket; }  # the private, versioned App state bucket
backups_region() { yml_get "$GROUP_VARS" backups_region; }
operator_user()  { yml_get "$GROUP_VARS" operator_user; }   # the SSH user on every Server

# ensure_bucket <bucket> <region> -> creates the S3 bucket if it doesn't exist yet. Dies if the name is
#   taken by another account (403) or AWS can't be asked. The caller then (re)applies its settings.
ensure_bucket() {
  local bucket=$1 region=$2 err cfg=()
  if err=$(aws s3api --region "$region" head-bucket --bucket "$bucket" 2>&1); then
    log "bucket $bucket exists: re-applying settings"
  elif grep -qiE 'not ?found|404' <<<"$err"; then
    log "creating bucket $bucket in $region"
    [[ $region == us-east-1 ]] || cfg=(--create-bucket-configuration "LocationConstraint=$region")
    aws s3api --region "$region" create-bucket --bucket "$bucket" "${cfg[@]}" >/dev/null
    aws s3api --region "$region" wait bucket-exists --bucket "$bucket"
  else
    die "can't use bucket $bucket (taken by another account, or no credentials?): $err"
  fi
}

# s3_tags <key=value>... -> TagSet for `s3api put-bucket-tagging --tagging`
s3_tags() {
  local kv out=()
  for kv in "$@"; do out+=("{Key=${kv%%=*},Value=${kv#*=}}"); done
  (IFS=,; printf 'TagSet=[%s]\n' "${out[*]}")
}

# instance <server> -> "<id> <state> <public ip|None>" of the EC2 instance tagged Name=<aws_name_tag>.
# Never hard-code instance IDs: this repo is public.
instance() {
  local tag region out n
  tag=$(server_cfg "$1" aws_name_tag)
  region=$(server_cfg "$1" region)
  out=$(aws ec2 describe-instances --region "$region" \
    --filters "Name=tag:Name,Values=$tag" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].[InstanceId,State.Name,PublicIpAddress]' --output text) \
    || die "AWS lookup failed (credentials? try: aws sts get-caller-identity)"
  n=$(grep -c . <<<"$out" || true)
  ((n == 1)) || die "expected 1 EC2 instance tagged Name=$tag in $region, found $n"
  awk '{print $1, $2, $3}' <<<"$out"
}

# resolve <name> -> its IPv4 addresses (CNAMEs followed), one per line
resolve() { dig +short "$1" A | grep -E '^[0-9]+(\.[0-9]+){3}$' || true; }

# preflight <server> <ssh host> -> dies unless the instance is running and <ssh host> resolves to it.
# SKIP_AWS_CHECK=1 skips both (testing only, e.g. while the laptop has no AWS credentials).
preflight() {
  local server=$1 host=$2 id state ip
  if [[ ${SKIP_AWS_CHECK:-0} == 1 ]]; then
    warn "################################################################"
    warn "SKIP_AWS_CHECK=1: NOT checking that $server is running or that"
    warn "$host points at it. Testing only. You may be deploying to the"
    warn "wrong host. Unset it for real deploys."
    warn "################################################################"
    return 0
  fi
  local info
  info=$(instance "$server")
  read -r id state ip <<<"$info"
  [[ $state == running ]] || die "$server ($id) is $state, not running. $N8N_HINT"
  [[ $ip != None && -n $ip ]] || die "$server ($id) is running but has no public IP yet. $N8N_HINT"
  resolve "$host" | grep -qxF "$ip" \
    || die "DNS is stale: $host resolves to '$(resolve "$host" | paste -sd, -)', but $server is at $ip. $N8N_HINT"
  log "preflight ok: $server ($id) running at $ip, $host points at it"
}

# render_templates <decrypted dotenv> <src dir> <out dir>
#   Every <src>/**/X.template becomes <out>/X with ${KEY} replaced by KEY's value from the dotenv file.
#   - a KEY missing from the secrets file is an error;
#   - a value of REPLACE_ME (not set yet by the Operator) drops the whole line, with a warning;
#   - ${KEY:?} (as in the shell: required) is the same, except that REPLACE_ME is an error too. For settings
#     that must never go out unset, e.g. Reunion's SteamIdHashSalt;
#   - values must be [A-Za-z0-9_.:@+/=-] only, so they can't break out of a quoted cfg/ini value.
render_templates() {
  python3 -I - "$@" <<'PY'
import pathlib, re, sys
env_file, src, out = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
env = {}
for line in open(env_file):
    line = line.rstrip("\n")
    if line and not line.startswith("#") and "=" in line:
        k, v = line.split("=", 1)
        env[k] = v
errors = [f"secret {k} has characters outside [A-Za-z0-9_.:@+/=-]" for k, v in env.items()
          if not re.fullmatch(r"[A-Za-z0-9_.:@+/=-]+", v)]
ph = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(:\?)?\}")
for tpl in sorted(src.rglob("*.template")):
    rel = tpl.relative_to(src)
    lines = []
    for n, line in enumerate(tpl.read_text().splitlines(keepends=True), 1):
        found = ph.findall(line)
        errors += [f"{rel}:{n} uses ${{{k}}} but the secrets file has no {k}" for k, _ in found if k not in env]
        errors += [f"{rel}:{n} requires {k}, but it is REPLACE_ME (set it with sops)"
                   for k, req in found if req and env.get(k) == "REPLACE_ME"]
        unset = [k for k, req in found if not req and env.get(k) == "REPLACE_ME"]
        if any(env.get(k) == "REPLACE_ME" for k, _ in found):
            if unset:  # a required one is already an error above: one message per cause
                print(f"!! {', '.join(unset)} is REPLACE_ME: dropped line {n} of {rel} (set it with sops)", file=sys.stderr)
            continue
        lines.append(ph.sub(lambda m: env.get(m.group(1), ""), line))
    dest = out / str(rel)[: -len(".template")]
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text("".join(lines))
if errors:
    sys.exit("✗ " + "\n✗ ".join(errors))
PY
}
