#!/usr/bin/env bash
# scripts/test-fastdl.sh -> the parts of scripts/aws-fastdl-setup.sh that run without AWS: reading an App's
# sv_downloadurl, and the CloudFront Function that maps its path onto the App's bucket prefix (run in node).
# Then the whole script against a stubbed aws: how it creates the distribution and handles the alias.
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

# --- aws-fastdl-setup.sh against a stubbed aws (certificate, function, distribution, alias) -------
# The stub keeps the distribution's config in $STUB/dist.json; create-distribution with an alias another
# distribution holds fails like CloudFront does (CNAMEAlreadyExists) while $STUB/conflict exists.
fastdl_sandbox() {
  sb=$(mktemp -d); mkdir -p "$sb/bin"
  cat >"$sb/bin/aws" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB/aws.log"
arg() { local a; while [[ $# -gt 1 ]]; do [[ $1 == "$want" ]] && { echo "$2"; return; }; shift; done; }
case " $* " in
  *" list-certificates "*) echo "arn:aws:acm:us-east-1:000000000000:certificate/stub" ;;
  *" describe-certificate "*)
    printf '{"Certificate":{"Status":"%s","DomainValidationOptions":[{"ResourceRecord":{"Name":"_v.dl.example.","Value":"_x.acm-validations.aws."}}]}}\n' \
      "$(cat "$STUB/cert.status")" ;;
  *" describe-function "*" --stage LIVE "*) echo "arn:aws:cloudfront::000000000000:function/stub" ;;
  *" describe-function "*|*" update-function "*|*" create-function "*) echo ETAG ;;
  *" list-tags-for-resource "*) echo '{"Tags":{"Items":[]}}' ;;
  *" list-cache-policies "*) echo policy-id ;;
  *" list-distributions "*) [[ -e $STUB/dist.json ]] && echo EDIST || echo None ;;
  *" create-distribution "*)
    want=--distribution-config; f=$(arg "$@"); f=${f#file://}
    if [[ -e $STUB/conflict ]] && jq -e '.Aliases.Quantity > 0' "$f" >/dev/null; then
      echo "An error occurred (CNAMEAlreadyExists)" >&2; exit 254
    fi
    jq 'del(.CallerReference) + {CallerReference: "ref"}' "$f" >"$STUB/dist.json"; echo EDIST ;;
  *" get-distribution-config "*" --query "*) jq -r '.Aliases.Items // [] | .[]' "$STUB/dist.json" ;;
  *" get-distribution-config "*) jq '{ETag: "E1", DistributionConfig: .}' "$STUB/dist.json" ;;
  *" update-distribution "*)
    want=--distribution-config; f=$(arg "$@"); f=${f#file://}
    if [[ -e $STUB/conflict ]] && jq -e '.Aliases.Quantity > 0' "$f" >/dev/null; then
      echo "An error occurred (CNAMEAlreadyExists)" >&2; exit 254
    fi
    cp "$f" "$STUB/dist.json" ;;
  *" list-conflicting-aliases "*) [[ -e $STUB/conflict ]] && echo 1 || echo 0 ;;
  *" get-distribution "*DomainName*) echo dstub.cloudfront.net ;;
  *" get-distribution "*Distribution.ARN*) echo arn:aws:cloudfront::000000000000:distribution/EDIST ;;
  *" get-distribution "*) echo Deployed ;;
esac
SH
  chmod +x "$sb/bin/aws"
  echo ISSUED >"$sb/cert.status"
}
fastdl() {  # fastdl -> runs aws-fastdl-setup.sh fun-gru1 cs16 with the stub; sets $out, $rc
  out=$(cd "$root" && env STUB="$sb" PATH="$sb/bin:$PATH" scripts/aws-fastdl-setup.sh fun-gru1 cs16 2>&1)
  rc=$?
}
dist_aliases() { jq -c '.Aliases' "$sb/dist.json" 2>/dev/null; }
updates() { grep -c "update-distribution " "$sb/aws.log"; }

fastdl_sandbox
touch "$sb/conflict"
fastdl
check "first run, cert ISSUED, alias held elsewhere: creates without alias, then reports the conflict" "0 {\"Quantity\":0} conflict" \
  "$rc $(dist_aliases) $(grep -q "still holds" <<<"$out" && grep -q "list-conflicting-aliases" "$sb/aws.log" && echo conflict)"
rm -rf "$sb"

fastdl_sandbox
fastdl
check "first run, cert ISSUED, alias free: creates, then adds the alias" "0 [\"cs16fastdl.davi.dev.br\"]" \
  "$rc $(jq -c '.Aliases.Items' "$sb/dist.json" 2>/dev/null)"
t="Key=project,Value=fun-servers},{Key=server,Value=fun-gru1},{Key=app,Value=cs16}]"
check "certificate, Function and distribution are tagged as fun resources of the Server and App" "cert function dist" \
  "$(grep -q "add-tags-to-certificate .*Key=project,Value=fun-servers Key=server,Value=fun-gru1 Key=app,Value=cs16" "$sb/aws.log" && echo cert) $(
     grep -qF "tag-resource --resource arn:aws:cloudfront::000000000000:function/stub --tags Items=[{$t" "$sb/aws.log" && echo function) $(
     grep -qF "tag-resource --resource arn:aws:cloudfront::000000000000:distribution/EDIST --tags Items=[{$t" "$sb/aws.log" && echo dist)"
n=$(updates)
fastdl
check "a re-run changes nothing" "0 $n up to date" \
  "$rc $(updates) $(grep -q "already up to date" <<<"$out" && echo up to date)"
rm -rf "$sb"

fastdl_sandbox
echo PENDING_VALIDATION >"$sb/cert.status"
fastdl
check "first run, cert pending: creates without alias, asks for the validation record" "0 {\"Quantity\":0} next" \
  "$rc $(dist_aliases) $(grep -q "wait until the certificate is ISSUED" <<<"$out" && echo next)"
rm -rf "$sb"

exit "$fail"
