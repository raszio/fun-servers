#!/usr/bin/env bash
# scripts/aws-backups-bucket-setup.sh -> creates the private fun backups bucket if missing, then (re)applies its
# settings. Re-runnable: run it again after changing anything here (docs/adr/0004).
# - Name and region: backups_bucket and backups_region in ansible/group_vars/all.yml.
# - Block Public Access all on, bucket-owner-enforced (no ACLs), SSE-S3 encryption, TLS-only policy.
# - Versioning on; noncurrent versions expire after 30 days, so an overwrite or delete is recoverable for 30 days.
# - Layout: <bucket>/<server>/<app>/state/. Each Server's instance role reaches only its own <server>/ prefix
#   (scripts/aws-server-role-setup.sh).
# - Tagged project=fun-servers (docs/adr/0002). No server tag: it holds every Server's prefix.
source "$(dirname "$0")/lib.sh"
need aws

bucket=$(backups_bucket)
region=$(backups_region)
s3api() { aws s3api --region "$region" "$@"; }

ensure_bucket "$bucket" "$region"

s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
s3api put-bucket-ownership-controls --bucket "$bucket" \
  --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'
s3api put-bucket-encryption --bucket "$bucket" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
s3api put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration '{"Rules":[{
  "ID":"expire-noncurrent-30d","Status":"Enabled","Filter":{"Prefix":""},
  "NoncurrentVersionExpiration":{"NoncurrentDays":30},
  "Expiration":{"ExpiredObjectDeleteMarker":true},
  "AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}' >/dev/null
s3api put-bucket-policy --bucket "$bucket" --policy "{
  \"Version\":\"2012-10-17\",
  \"Statement\":[{\"Sid\":\"DenyInsecureTransport\",\"Effect\":\"Deny\",\"Principal\":\"*\",\"Action\":\"s3:*\",
    \"Resource\":[\"arn:aws:s3:::$bucket\",\"arn:aws:s3:::$bucket/*\"],
    \"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}}}]}"
s3api put-bucket-tagging --bucket "$bucket" --tagging "$(s3_tags "project=$TAG_PROJECT")"
log "bucket $bucket: private, encrypted, versioned, noncurrent versions expire after 30 days, TLS only, tagged"

cat <<MSG
Next: give each Server a role that reaches only its own prefix:
  scripts/aws-server-role-setup.sh <server>
MSG
