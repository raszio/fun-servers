#!/usr/bin/env bash
# scripts/test-fastdl.sh -> the parts of scripts/aws-fastdl-setup.sh that run without AWS: reading an App's
# sv_downloadurl, and the CloudFront Function that maps its path onto the App's bucket prefix (run in node).
# Run by CI and by `make lint`. Nothing talks to AWS.
set -uo pipefail
root=$(git rev-parse --show-toplevel) || exit 1
fail=0
check() {  # check <case name> <expected> <actual>
  if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1"; echo "     want: $2"; echo "     got:  $3"; fail=1; fi
}
download_url() { bash -c 'source "$1/scripts/lib.sh"; download_url "$2"' _ "$root" "$1"; }

# --- download_url <app dir> -> "<host> <path>" ---------------------------------------
sb=$(mktemp -d)
printf '// x\nsv_downloadurl "http://dl.example.test/cstrike/" // fast\nsv_allowdownload 1\n' >"$sb/server.cfg.template"
check "download_url splits sv_downloadurl into host and path" "dl.example.test /cstrike/" "$(download_url "$sb" 2>&1)"
printf 'sv_allowdownload 1\n' >"$sb/server.cfg.template"
check "download_url refuses an App without sv_downloadurl" "refused" \
  "$(download_url "$sb" >/dev/null 2>&1 && echo accepted || echo refused)"
rm -rf "$sb"

# --- CloudFront Function (viewer request) ----------------------------------------------
rewrite() {  # rewrite <download path> <uri> -> uri the origin sees, or "status <code>"
  sed "s#__DOWNLOAD_PATH__#$1#" "$root/scripts/fastdl-rewrite.js" | node -e '
    let src = ""; process.stdin.on("data", d => src += d).on("end", () => {
      const handler = new Function(src + "; return handler;")();
      const r = handler({request: {uri: process.argv[1], headers: {}, querystring: {}}});
      console.log(r.statusCode ? "status " + r.statusCode : r.uri);
    });' "$2"
}
check "a map under the download path reaches maps/ under the App prefix" "/maps/de_x.bsp" "$(rewrite /cstrike/ /cstrike/maps/de_x.bsp)"
check "nested content keeps its game-dir path" "/sound/misc/a.wav" "$(rewrite /cstrike/ /cstrike/sound/misc/a.wav)"
check "a root download path changes nothing" "/maps/de_x.bsp" "$(rewrite / /maps/de_x.bsp)"
check "anything outside the download path is not served" "status 404" "$(rewrite /cstrike/ /maps/de_x.bsp)"

exit "$fail"
