#!/usr/bin/env bash
# scripts/aws-server-role-setup.sh <server> -> creates the Server's IAM role + instance profile if missing,
# (re)applies their policies, and attaches the profile to the Server's EC2 instance. Re-runnable.
# - Role and profile: <server>-server. Only EC2 can assume it; no static keys ever go on the Server.
# - Inline policy app-state-backups: list, read and write ONLY <backups bucket>/<server>/ (no delete: the
#   bucket is versioned, and nothing on the Server can destroy a backup). Nothing else in S3.
# - Managed policy AmazonSSMManagedInstanceCore: SSM Session Manager break-glass (docs/runbooks/break-glass.md).
# - The instance is found by its Name tag (aws_name_tag in servers/<server>/server.yml), never by ID.
#   Attaching or replacing the profile needs no reboot; it works on a stopped instance too.
source "$(dirname "$0")/lib.sh"
need aws

[[ $# -eq 1 ]] || die "usage: scripts/aws-server-role-setup.sh <server>"
server=$1
region=$(server_cfg "$server" region)
bucket=$(backups_bucket)
role=$server-server
[[ -n $bucket ]] || die "no backups_bucket in ansible/group_vars/all.yml"

trust='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
policy="{
  \"Version\":\"2012-10-17\",
  \"Statement\":[
    {\"Sid\":\"ListOwnPrefix\",\"Effect\":\"Allow\",\"Action\":\"s3:ListBucket\",\"Resource\":\"arn:aws:s3:::$bucket\",
     \"Condition\":{\"StringLike\":{\"s3:prefix\":[\"$server/*\"]}}},
    {\"Sid\":\"ReadWriteOwnPrefix\",\"Effect\":\"Allow\",\"Action\":[\"s3:GetObject\",\"s3:PutObject\"],
     \"Resource\":\"arn:aws:s3:::$bucket/$server/*\"}]}"

if aws iam get-role --role-name "$role" >/dev/null 2>&1; then
  aws iam update-assume-role-policy --role-name "$role" --policy-document "$trust"
  log "role $role exists"
else
  aws iam create-role --role-name "$role" --assume-role-policy-document "$trust" \
    --description "fun-servers: $server instance role (own backups prefix + SSM)" >/dev/null
  log "created role $role"
fi
aws iam put-role-policy --role-name "$role" --policy-name app-state-backups --policy-document "$policy"
aws iam attach-role-policy --role-name "$role" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore

if ! aws iam get-instance-profile --instance-profile-name "$role" >/dev/null 2>&1; then
  aws iam create-instance-profile --instance-profile-name "$role" >/dev/null
  log "created instance profile $role"
fi
roles=$(aws iam get-instance-profile --instance-profile-name "$role" --query 'InstanceProfile.Roles[].RoleName' --output text)
if ! grep -qw -- "$role" <<<"$roles"; then
  aws iam add-role-to-instance-profile --instance-profile-name "$role" --role-name "$role"
  # Associating a brand-new profile right away can leave the association stuck in "associating" (seen on
  # fun-gru1): give IAM time to propagate first.
  log "waiting 20s for IAM to propagate the new instance profile"
  sleep 20
fi
profile_arn=$(aws iam get-instance-profile --instance-profile-name "$role" --query 'InstanceProfile.Arn' --output text)

read -r id _ <<<"$(instance "$server")"
read -r assoc current astate <<<"$(aws ec2 describe-iam-instance-profile-associations --region "$region" \
  --filters "Name=instance-id,Values=$id" "Name=state,Values=associating,associated" \
  --query 'IamInstanceProfileAssociations[0].[AssociationId,IamInstanceProfile.Arn,State]' --output text)"
if [[ $current == "$profile_arn" ]]; then
  log "$server ($id) already uses instance profile $role ($astate)"
  [[ $astate == associated ]] || warn "still $astate. If it stays that way for minutes: aws ec2 disassociate-iam-instance-profile --region $region --association-id $assoc, then re-run this script"
else
  # A new profile takes a few seconds to become usable by EC2: retry.
  for try in 1 2 3 4 5 6 7 8 9 10; do
    if [[ $assoc == None || -z $assoc ]]; then
      aws ec2 associate-iam-instance-profile --region "$region" --instance-id "$id" \
        --iam-instance-profile "Name=$role" >/dev/null 2>&1 && break
    else
      aws ec2 replace-iam-instance-profile-association --region "$region" --association-id "$assoc" \
        --iam-instance-profile "Name=$role" >/dev/null 2>&1 && break
    fi
    ((try < 10)) || die "could not attach instance profile $role to $server ($id)"
    sleep 6
  done
  log "attached instance profile $role to $server ($id)"
fi

cat <<MSG
Next (no reboot needed):
  make provision HOST=$server          # installs fun-app-state and the backup units
  ssh <operator>@<server dns> 'aws sts get-caller-identity'   # shows assumed-role/$role
SSM registers within a few minutes (or: sudo systemctl restart amazon-ssm-agent on the Server).
MSG
