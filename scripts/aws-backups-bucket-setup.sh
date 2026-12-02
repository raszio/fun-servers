#!/usr/bin/env bash
# scripts/aws-backups-bucket-setup.sh -> creates the private fun backups bucket if missing, then (re)applies its
# settings. Re-runnable: run it again after changing anything here (docs/adr/0004).
# - Name: backups_bucket in ansible/group_vars/all.yml. Region: sa-east-1 (the name carries it).
# - Block Public Access all on, bucket-owner-enforced (no ACLs), SSE-S3 encryption, TLS-only policy.
# - Versioning on; noncurrent versions expire after 30 days, so an overwrite or delete is recoverable for 30 days.
# - Layout: <bucket>/<server>/<app>/state/. Each Server's instance role reaches only its own <server>/ prefix
#   (scripts/aws-server-role-setup.sh).
source "$(dirname "$0")/lib.sh"
need aws

bucket=$(backups_bucket)
region=sa-east-1
[[ -n $bucket ]] || die "no backups_bucket in ansible/group_vars/all.yml"
s3() { aws s3api --region "$region" "$@"; }

if s3 head-bucket --bucket "$bucket" >/dev/null 2>&1; then
  log "bucket $bucket exists"
else
  # 403 = the name belongs to someone else's account; 404 = free to create
  err=$(s3 head-bucket --bucket "$bucket" 2>&1 || true)
  grep -q 404 <<<"$err" || die "can't use bucket $bucket: $err"
  s3 create-bucket --bucket "$bucket" --create-bucket-configuration "LocationConstraint=$region" >/dev/null
  s3 wait bucket-exists --bucket "$bucket"
  log "created bucket $bucket"
fi

s3 put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
s3 put-bucket-ownership-controls --bucket "$bucket" \
  --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'
s3 put-bucket-encryption --bucket "$bucket" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
s3 put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
s3 put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration '{"Rules":[{
  "ID":"expire-noncurrent-30d","Status":"Enabled","Filter":{"Prefix":""},
  "NoncurrentVersionExpiration":{"NoncurrentDays":30},
  "Expiration":{"ExpiredObjectDeleteMarker":true},
  "AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}' >/dev/null
s3 put-bucket-policy --bucket "$bucket" --policy "{
  \"Version\":\"2012-10-17\",
  \"Statement\":[{\"Sid\":\"DenyInsecureTransport\",\"Effect\":\"Deny\",\"Principal\":\"*\",\"Action\":\"s3:*\",
    \"Resource\":[\"arn:aws:s3:::$bucket\",\"arn:aws:s3:::$bucket/*\"],
    \"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}}}]}"
log "bucket $bucket: private, encrypted, versioned, noncurrent versions expire after 30 days, TLS only"

cat <<MSG
Next: give each Server a role that reaches only its own prefix:
  scripts/aws-server-role-setup.sh <server>
MSG
