#!/usr/bin/env bash
# scripts/aws-assets-bucket-setup.sh <server> -> creates/hardens the Server's public fun assets bucket (docs/adr/0004).
# Re-runnable: creates the bucket if it's missing, then (re)applies every setting below.
# - Bucket name and region: assets_bucket and region in servers/<server>/server.yml.
# - Anyone can GET objects (fastdl: the HL client downloads over plain HTTP). Nobody anonymous can list,
#   write or delete. Public access only through the bucket policy: ACLs are disabled and ignored.
#   The fastdl CloudFront distribution reads it as a public origin (scripts/aws-fastdl-setup.sh).
#   No DenyInsecureTransport statement on purpose: HL clients only speak HTTP.
# - Versioned, noncurrent versions expire after 30 days: a bad `aws s3 sync --delete` is recoverable.
# - SSE-S3 (AES256) at rest; incomplete multipart uploads are aborted after 7 days.
source "$(dirname "$0")/lib.sh"
need aws

[[ $# -eq 1 ]] || die "usage: scripts/aws-assets-bucket-setup.sh <server>"
server=$1
bucket=$(server_cfg "$server" assets_bucket)
region=$(server_cfg "$server" region)
s3api() { aws s3api --region "$region" "$@"; }

if err=$(s3api head-bucket --bucket "$bucket" 2>&1); then
  log "bucket $bucket exists: re-applying settings"
elif grep -qiE 'not ?found|404' <<<"$err"; then
  log "creating bucket $bucket in $region"
  if [[ $region == us-east-1 ]]; then
    s3api create-bucket --bucket "$bucket" >/dev/null
  else
    s3api create-bucket --bucket "$bucket" --region "$region" --create-bucket-configuration "LocationConstraint=$region" >/dev/null
  fi
else
  die "can't check bucket $bucket (taken by another account, or no credentials?): $err"
fi

s3api put-bucket-ownership-controls --bucket "$bucket" \
  --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'
s3api put-bucket-encryption --bucket "$bucket" \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
s3api put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration '{"Rules":[{"ID":"expire-noncurrent-and-abort-mpu","Status":"Enabled","Filter":{},"NoncurrentVersionExpiration":{"NoncurrentDays":30},"Expiration":{"ExpiredObjectDeleteMarker":true},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}' >/dev/null
s3api put-public-access-block --bucket "$bucket" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false
s3api put-bucket-policy --bucket "$bucket" --policy "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"PublicReadObjects\",\"Effect\":\"Allow\",\"Principal\":\"*\",\"Action\":\"s3:GetObject\",\"Resource\":\"arn:aws:s3:::$bucket/*\"}]}"

log "bucket $bucket ready: https://$bucket.s3.$region.amazonaws.com/<key> (and http://)"
cat <<MSG
Next: upload App content under s3://$bucket/<app>/ (docs/runbooks/app-content.md), then deploy.
MSG
