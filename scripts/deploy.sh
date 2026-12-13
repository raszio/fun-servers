#!/usr/bin/env bash
# scripts/deploy.sh [--name <project>] [--port <udp port>] [--ssh-name <dns name>] <server> <app>
#   -> brings servers/<server>/apps/<app>/ up on the Server, exactly as committed (HEAD), via SSH (docs/adr/0001).
# - Refuses unless the Server's EC2 instance (Name tag = aws_name_tag in server.yml) is running and the
#   name we SSH to resolves to its current public IP (docs/adr/0003). SKIP_AWS_CHECK=1 skips this: testing only.
# - Decrypts secrets.sops.env on this laptop into a 0700 temp dir (removed on exit), renders every
#   *.template, and ships the results to <app dir>/rendered/ on the Server (dir 0700, files 0600,
#   owned by uid 1000 = the container user). Plaintext never touches the repo tree.
# - Recreates the App's containers when rendered/ changed: compose mounts single rendered files, which stay
#   pinned to the old file, and compose itself sees no change. The decision: the sha256 of rendered/ differs
#   from <app dir>/.rendered.sha256 (written after each successful `up`), or, with no hash stored yet,
#   rsync changed a file in rendered/. A deploy that failed before `up` is caught by the next one.
# - --name: compose project and folder on the Server (default: <app>), for a side-by-side test deploy.
#   --port: written as GAME_PORT to <app dir>/.env for compose. --ssh-name: name to SSH to instead of the
#   Server's own DNS name, while that doesn't point at it yet (docs/runbooks/deploy-app.md).
# - App content (docs/runbooks/app-content.md): if the App has content.yml, syncs s3://<assets_bucket
#   from server.yml>/<prefix>/ into a cache on this laptop, refuses if a map named in mapcycle.txt or
#   maps.ini is neither in that content nor in stock-maps.txt, or a sound named in AQS.ini is not in it,
#   then rsyncs it to <app dir>/content/ on the Server (exact mirror). Pushed from the laptop: the Server
#   has no AWS credentials.
# - App state (bans, stats, a controller's database): files compose mounts from ./state/, or ./state itself as
#   one directory mount, live in <app dir>/state/ on the Server and are never synced over. Before `up`, the
#   Server's fun-app-state (Ansible role app_state) restores state/ from the backups bucket if it is empty
#   (rebuilt Server), subdirectories included, and creates any listed file still missing as an empty file.
# - Refuses to touch a compose project that has containers not deployed from this App folder.
# Never rolls back by itself: rollback is `git revert` + deploy again.
source "$(dirname "$0")/lib.sh"
need aws dig sops ssh rsync git python3 tar

usage="usage: scripts/deploy.sh [--name <project>] [--port <udp port>] [--ssh-name <dns name>] <server> <app>"
name='' port='' host='' args=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --name|--port|--ssh-name) [[ -n ${2:-} ]] || die "$1 needs a value. $usage" ;;&
    --name) name=$2; shift 2 ;;
    --port) port=$2; shift 2 ;;
    --ssh-name) host=$2; shift 2 ;;
    -*) die "unknown option $1. $usage" ;;
    *) args+=("$1"); shift ;;
  esac
done
[[ ${#args[@]} -eq 2 ]] || die "$usage"
server=${args[0]} app=${args[1]}
src=servers/$server/apps/$app
[[ -d $src ]] || die "no such App: $src"
name=${name:-$app}
[[ $name =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "--name must be a compose project name: $name"
[[ -z $port || ($port =~ ^[0-9]+$ && $port -ge 1024 && $port -le 65535) ]] || die "--port must be 1024-65535: $port"
host=${host:-$(server_cfg "$server" dns)}
target=$(operator_user)@$host
dir=$(apps_dir)/$name

preflight "$server" "$host"

[[ -z $(git status --porcelain -- "$src") ]] \
  || warn "uncommitted changes under $src are NOT deployed (deploying HEAD $(git rev-parse --short HEAD))"

umask 077
work=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/fun-deploy.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/app" "$work/rendered"
git archive HEAD "$src" | tar -x -C "$work/app" --strip-components=4

if [[ -f $work/app/secrets.sops.env ]]; then
  sops --decrypt --input-type dotenv --output-type dotenv "$work/app/secrets.sops.env" >"$work/secrets.env"
else
  : >"$work/secrets.env"
fi
render_templates "$work/secrets.env" "$work/app" "$work/rendered" || die "rendering failed: nothing was sent to $host"
rendered_hash=$(cd "$work/rendered" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0r sha256sum | sha256sum)
rendered_hash=${rendered_hash%% *}
find "$work/app" -name '*.template' -delete
rm -f "$work/app/secrets.sops.env"
[[ -z $port ]] || printf 'GAME_PORT=%s\n' "$port" >"$work/app/.env"
# State files = every bind mount source under ./state/ in compose.yml. A mount of ./state itself (an App whose
# state is a directory tree) lists no files but still needs the restore.
mapfile -t state_files < <(sed -n -E 's#^[[:space:]]*-[[:space:]]*"?\./state/([^:"]+):.*#\1#p' "$work/app/compose.yml" 2>/dev/null)
state_dir=0
grep -qE '^[[:space:]]*-[[:space:]]*"?\./state/?:' "$work/app/compose.yml" 2>/dev/null && state_dir=1

content=''
if [[ -f $work/app/content.yml ]]; then
  bucket=$(server_cfg "$server" assets_bucket)
  url=s3://$bucket/$(yml_get "$work/app/content.yml" prefix)
  content=${XDG_CACHE_HOME:-$HOME/.cache}/fun-servers/assets/${url#s3://}
  log "fetching $url/ into $content"
  mkdir -p "$content"
  aws s3 sync "$url/" "$content/" --delete --only-show-errors --region "$(server_cfg "$server" region)" \
    || die "couldn't fetch App content from $url/: nothing was sent to $host"
  check_maps "$work/app" "$content" "$url" \
    || die "maps missing from the App content: upload them to $url/maps/ or remove them from the list. Nothing was sent to $host"
  check_sounds "$work/app" "$content" "$url" \
    || die "sounds missing from the App content: upload them to $url/sound/ or remove them from AQS.ini. Nothing was sent to $host"
fi

log "syncing $src@$(git rev-parse --short HEAD) to $target:$dir"
rsync -rlt --delete --chmod=D0755,F0644 --exclude=/rendered/ --exclude=/logs/ --exclude=/state/ --exclude=/content/ \
  --exclude=/.rendered.sha256 \
  "$work/app/" "$target:$dir/"
if [[ -n $content ]]; then
  log "syncing App content to $target:$dir/content/"
  rsync -rlt --delete --chmod=D0755,F0644 "$content/" "$target:$dir/content/"
fi
# --checksum: an unchanged file keeps its inode (what a running container's single-file mount still sees).
# -p with --chown/--chmod: owner and mode are (re)set on every file, changed or not.
rendered_changes=$(rsync -rltp --checksum --itemize-changes --delete --rsync-path="sudo rsync" \
  --chown=1000:1000 --chmod=D0700,F0600 "$work/rendered/" "$target:$dir/rendered/") \
  || die "couldn't sync rendered/ to $host"
rendered_synced=0
grep -qE '^(<f|\*deleting)' <<<"$rendered_changes" && rendered_synced=1

log "docker compose up (project $name)"
ssh "$target" bash -s -- "$name" "$dir" "$rendered_hash" "$rendered_synced" "$state_dir" "${state_files[@]}" <<'REMOTE'
set -euo pipefail
name=$1 dir=$2 rendered_hash=$3 rendered_synced=$4 state_dir=$5; shift 5
cd "$dir"
exec 9>"/tmp/fun-deploy-$name.lock"
flock -n 9 || { echo "✗ another deploy of $name is running" >&2; exit 1; }
# Never take over containers this repo didn't create (e.g. the legacy cs16_dedicated is project "cs16").
foreign=$(docker ps -a --filter "label=com.docker.compose.project=$name" \
  --format '{{.Names}} {{.Label "com.docker.compose.project.working_dir"}}' | awk -v d="$dir" '$2 != d {print $1}')
[[ -z $foreign ]] || { echo "✗ compose project $name has containers not deployed from $dir: $foreign. Refusing; use --name for a side-by-side deploy." >&2; exit 1; }
sudo install -d -o 1000 -g 1000 -m 0750 logs
# State: restore from the backups bucket if empty, create missing files (else compose makes them dirs)
if [[ $# -gt 0 || $state_dir == 1 ]]; then
  command -v fun-app-state >/dev/null || { echo "✗ fun-app-state missing on this Server: run make provision first" >&2; exit 1; }
  sudo fun-app-state restore "$name" "$@"
fi
docker compose -p "$name" config -q
# rendered/ is mounted file by file: a container keeps the file it started with, so recreate when it changed.
deployed_hash=$(cat .rendered.sha256 2>/dev/null || true)
recreate=()
if [[ -n $deployed_hash && $deployed_hash != "$rendered_hash" ]] || [[ -z $deployed_hash && $rendered_synced == 1 ]]; then
  echo "rendered/ changed since the last deploy: recreating the containers"
  recreate=(--force-recreate)
fi
docker compose -p "$name" up -d --build --remove-orphans "${recreate[@]}"
printf '%s\n' "$rendered_hash" >.rendered.sha256
docker compose -p "$name" ps
REMOTE
log "deployed $app to $server as $name${port:+ on port $port}"
