#!/usr/bin/env bash
# scripts/aws-fastdl-setup.sh [--move-alias] <server> <app> -> fastdl CDN for an App: an ACM certificate
# (us-east-1) for its download host and a CloudFront distribution over the Server's fun assets bucket.
# Runbook: docs/runbooks/fastdl.md. Re-runnable: finds what exists (cert by domain, distribution by comment,
# function by name) and (re)applies the settings below.
# - Host and path come from sv_downloadurl in the App's server.cfg.template; the origin path is the App's
#   prefix (content.yml). A CloudFront Function (scripts/fastdl-rewrite.js) strips the download path:
#   http://<host>/cstrike/maps/de_x.bsp -> s3://<assets bucket>/cs16/maps/de_x.bsp.
# - Plain HTTP is served, never redirected: the HL client only downloads over HTTP. HTTPS works too.
# - Public origin (the bucket already allows anonymous GetObject, scripts/aws-assets-bucket-setup.sh): no OAC.
# - The distribution is always created without alias (only its *.cloudfront.net name). Once the certificate
#   is ISSUED, the same or a later run attaches it and adds the host as alias, unless another distribution of
#   the account still holds that alias: then it says so, and --move-alias moves it here (CloudFront
#   AssociateAlias, needs a TXT record).
# Prints the Cloudflare records to add by hand (DNS only). Never commit their values: this repo is public.
source "$(dirname "$0")/lib.sh"
need aws jq

move_alias=0
[[ ${1:-} == --move-alias ]] && { move_alias=1; shift; }
[[ $# -eq 2 ]] || die "usage: scripts/aws-fastdl-setup.sh [--move-alias] <server> <app>"
server=$1 app=$2
app_dir=servers/$server/apps/$app
[[ -d $app_dir ]] || die "no such App: $app_dir"
bucket=$(server_cfg "$server" assets_bucket)
region=$(server_cfg "$server" region)
prefix=$(yml_get "$app_dir/content.yml" prefix)
read -r host path < <(download_url "$app_dir")
name=fun-fastdl-$server-$app             # CloudFront Function name
comment="fun-servers fastdl $host"       # how a re-run finds the distribution
acm() { aws acm --region us-east-1 "$@"; }
cf() { aws cloudfront "$@"; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# docs/adr/0002: certificate, Function and distribution are tagged as fun resources of this Server and App
tags=("Key=project,Value=$TAG_PROJECT" "Key=server,Value=$server" "Key=app,Value=$app")
cf_tags="Items=[{Key=project,Value=$TAG_PROJECT},{Key=server,Value=$server},{Key=app,Value=$app}]"

# --- 1. certificate (CloudFront only uses us-east-1 certificates) ----------------------------
cert=$(acm list-certificates --certificate-statuses PENDING_VALIDATION ISSUED \
  --query "CertificateSummaryList[?DomainName=='$host'].CertificateArn | [0]" --output text)
if [[ -z $cert || $cert == None ]]; then
  log "requesting certificate for $host"
  cert=$(acm request-certificate --domain-name "$host" --validation-method DNS \
    --tags "Key=Name,Value=$name" --query CertificateArn --output text)
fi
acm add-tags-to-certificate --certificate-arn "$cert" --tags "Key=Name,Value=$name" "${tags[@]}"
for _ in {1..20}; do  # the validation record shows up a few seconds after the request
  acm describe-certificate --certificate-arn "$cert" >"$tmp/cert.json"
  validation=$(jq -r '.Certificate.DomainValidationOptions[0].ResourceRecord // empty | "\(.Name) \(.Value)"' "$tmp/cert.json")
  [[ -n $validation ]] && break
  sleep 3
done
[[ -n $validation ]] || die "certificate for $host has no DNS validation record yet: re-run in a minute"
read -r val_name val_value <<<"$validation"
cert_status=$(jq -r .Certificate.Status "$tmp/cert.json")
log "certificate for $host: $cert_status"

# --- 2. CloudFront Function: download path -> App prefix --------------------------------------
sed "s#__DOWNLOAD_PATH__#$path#" scripts/fastdl-rewrite.js >"$tmp/function.js"
fconfig=$(jq -nc --arg c "$comment" '{Comment: $c, Runtime: "cloudfront-js-2.0"}')
if etag=$(cf describe-function --name "$name" --query ETag --output text 2>/dev/null); then
  etag=$(cf update-function --name "$name" --if-match "$etag" --function-config "$fconfig" \
    --function-code "fileb://$tmp/function.js" --query ETag --output text)
else
  log "creating CloudFront Function $name"
  etag=$(cf create-function --name "$name" --function-config "$fconfig" \
    --function-code "fileb://$tmp/function.js" --query ETag --output text)
fi
cf publish-function --name "$name" --if-match "$etag" >/dev/null
function_arn=$(cf describe-function --name "$name" --stage LIVE \
  --query FunctionSummary.FunctionMetadata.FunctionARN --output text)
cf tag-resource --resource "$function_arn" --tags "$cf_tags"

# --- 3. distribution ------------------------------------------------------------------------
cache_policy=$(cf list-cache-policies --type managed \
  --query "CachePolicyList.Items[?CachePolicy.CachePolicyConfig.Name=='Managed-CachingOptimized'].CachePolicy.Id | [0]" --output text)
dist=$(cf list-distributions --query "DistributionList.Items[?Comment=='$comment'].Id | [0]" --output text)
[[ $dist == None ]] && dist=

# alias: only with an ISSUED certificate, and only if no other distribution holds it (or --move-alias)
alias=0 conflict=0 check_conflict=0
if [[ $cert_status == ISSUED ]]; then
  alias=1
  if [[ -z $dist ]] || ! cf get-distribution-config --id "$dist" --query "DistributionConfig.Aliases.Items" \
       --output text | grep -qxF "$host"; then
    # CloudFront only answers list-conflicting-aliases once the distribution exists with a certificate
    # covering the name, so create it or attach the certificate (without the alias) before asking.
    # Creating straight away with the alias would fail for good while another distribution holds it.
    alias=0 check_conflict=1
  fi
fi

want() {  # want <alias 0|1> -> the settings this script owns, as DistributionConfig JSON
  jq -n --arg comment "$comment" --arg origin "$bucket.s3.$region.amazonaws.com" --arg prefix "/$prefix" \
    --arg fn "$function_arn" --arg policy "$cache_policy" --arg cert "$cert" --arg host "$host" \
    --argjson alias "$1" --argjson acm "$([[ $cert_status == ISSUED ]] && echo 1 || echo 0)" '{
    Comment: $comment, Enabled: true, PriceClass: "PriceClass_All", HttpVersion: "http2", IsIPV6Enabled: true,
    DefaultRootObject: "",
    Aliases: (if $alias == 1 then {Quantity: 1, Items: [$host]} else {Quantity: 0} end),
    ViewerCertificate: (if $acm == 1
      # Certificate/CertificateSource/CloudFrontDefaultCertificate are what CloudFront echoes back;
      # listing them keeps re-runs a no-op.
      then {ACMCertificateArn: $cert, SSLSupportMethod: "sni-only", MinimumProtocolVersion: "TLSv1.2_2021",
            Certificate: $cert, CertificateSource: "acm", CloudFrontDefaultCertificate: false}
      else {CloudFrontDefaultCertificate: true} end),
    Origins: {Quantity: 1, Items: [{Id: "assets", DomainName: $origin, OriginPath: $prefix,
      S3OriginConfig: {OriginAccessIdentity: ""}}]},
    DefaultCacheBehavior: {
      TargetOriginId: "assets",
      ViewerProtocolPolicy: "allow-all",
      AllowedMethods: {Quantity: 2, Items: ["HEAD", "GET"], CachedMethods: {Quantity: 2, Items: ["HEAD", "GET"]}},
      Compress: false,
      CachePolicyId: $policy,
      FunctionAssociations: {Quantity: 1, Items: [{FunctionARN: $fn, EventType: "viewer-request"}]}
    }}'
}

apply() {  # apply <alias 0|1> -> create the distribution or update it to want(), only if something changed
  if [[ -z $dist ]]; then
    log "creating distribution ($comment)"
    want "$1" | jq --arg ref "$name-$(date +%s)" '. + {CallerReference: $ref}' >"$tmp/config.json"
    dist=$(cf create-distribution --distribution-config "file://$tmp/config.json" --query Distribution.Id --output text)
    return
  fi
  cf get-distribution-config --id "$dist" >"$tmp/current.json"
  want "$1" >"$tmp/want.json"
  # Merge onto the current config, so fields this script doesn't own keep their values.
  jq --slurpfile w "$tmp/want.json" '.DistributionConfig as $c | $w[0] as $w
    | ($c * ($w | del(.Origins))) | .Origins.Items[0] = ((.Origins.Items[0] // {}) * $w.Origins.Items[0])
    | .ViewerCertificate = $w.ViewerCertificate | .Aliases = $w.Aliases' \
    "$tmp/current.json" >"$tmp/config.json"
  if jq -e --slurpfile n "$tmp/config.json" '.DistributionConfig == $n[0]' "$tmp/current.json" >/dev/null; then
    log "distribution $dist already up to date"
  else
    log "updating distribution $dist"
    cf update-distribution --id "$dist" --if-match "$(jq -r .ETag "$tmp/current.json")" \
      --distribution-config "file://$tmp/config.json" >/dev/null
  fi
}

apply "$alias"
if ((check_conflict)); then
  cf wait distribution-deployed --id "$dist"
  n=$(cf list-conflicting-aliases --distribution-id "$dist" --alias "$host" \
    --query "length(ConflictingAliasesList.Items || \`[]\`)" --output text)
  if ((n == 0)); then alias=1; apply 1; else conflict=1; fi
fi
if ((conflict && move_alias)); then
  log "moving alias $host to distribution $dist (CloudFront checks the TXT record _$host)"
  cf associate-alias --target-distribution-id "$dist" --alias "$host"
  conflict=0 alias=1
  apply 1
fi

cf tag-resource --resource "$(cf get-distribution --id "$dist" --query Distribution.ARN --output text)" --tags "$cf_tags"
domain=$(cf get-distribution --id "$dist" --query Distribution.DomainName --output text)
state=$(cf get-distribution --id "$dist" --query Distribution.Status --output text)
log "distribution $dist: $state at $domain (alias: $([[ $alias == 1 ]] && echo "$host" || echo none))"

zone=${host#*.}
cat <<MSG

Cloudflare records, zone $zone, all DNS only (grey cloud), TTL Auto (docs/runbooks/fastdl.md):
  1. CNAME  ${val_name%."$zone".}  ->  ${val_value%.}     (ACM validation: keep it, renewals use it)
  2. CNAME  ${host%."$zone"}  ->  $domain
Check: curl -sI http://$domain${path}maps/<custom map>.bsp   -> 200, no Location header
MSG
if [[ $cert_status != ISSUED ]]; then
  echo "Next: add record 1, wait until the certificate is ISSUED (minutes), re-run this script to add the alias."
elif ((conflict)); then
  cat <<MSG
Another distribution of this account still holds $host (the old fastdl). To move it here:
  add TXT  _${host%."$zone"}  ->  $domain   (DNS only), then re-run with --move-alias.
MSG
else
  echo "Alias in place. Point record 2 at $domain if it isn't already."
fi
