# Break-glass access to a Server

Normal access is `ssh raszio@<server>.davi.dev.br` with the Operator's key. `ec2-user` and `root` have no SSH keys (`ssh_locked_users` in `ansible/group_vars/all.yml`, removed by the `ssh_lockdown` role on every `make provision`), so SSH as them is refused. Use this runbook only when `raszio` can't get in: lost key, broken sudoers, `raszio` account damaged.

Both paths below go through the AWS console or the `aws` CLI, so they need the AWS profile for the account the Server runs in ([ADR 0002](../adr/0002-existing-aws-root-account.md)). Instance IDs come from that profile or the console, never from this repo.

## 1. EC2 Instance Connect (works today)

Instance Connect pushes a one-time public key for `ec2-user`, valid for 60 seconds. sshd reads it through `AuthorizedKeysCommand /opt/aws/bin/eic_run_authorized_keys` (from the `ec2-instance-connect` package), not from `authorized_keys`, so the lockdown doesn't affect it. `make verify` asserts that hook is still configured. `ec2-user` keeps its sudo rights for this reason.

Requirements: port 22 open to wherever you connect from. The console's browser client connects from AWS's EC2 Instance Connect IP range for the region, which is **not** in the Operator SSH allowlist (`firewall` in `servers/<server>/server.yml`): add that range to the security group for the session, or use the CLI from an allowlisted IP.

- **Console:** EC2 → Instances → the Server → Connect → EC2 Instance Connect → user `ec2-user` → Connect.
- **CLI** (from an allowlisted IP, with your AWS profile):
  ```sh
  aws ec2-instance-connect ssh --instance-id <instance-id> --os-user ec2-user
  ```
  or push a key and SSH yourself within 60 seconds:
  ```sh
  aws ec2-instance-connect send-ssh-public-key --instance-id <instance-id> \
    --instance-os-user ec2-user --ssh-public-key file://~/.ssh/id_rsa.pub
  ssh ec2-user@<server>.davi.dev.br
  ```

## 2. SSM Session Manager

The Server's instance role (`<server>-server`, from `scripts/aws-server-role-setup.sh <server>`) carries `AmazonSSMManagedInstanceCore`, so the running `amazon-ssm-agent` registers with Systems Manager. The agent runs on the host, so the IMDS hop limit of 1 (which keeps containers away from the role, [Deploy an App](deploy-app.md)) doesn't affect it. No open port and no key needed; your laptop needs the AWS CLI's Session Manager plugin.

1. Check the Server is registered (PingStatus `Online`):
   ```sh
   aws ssm describe-instance-information --region <region> --query 'InstanceInformationList[].[InstanceId,PingStatus]'
   ```
   Not listed? Re-run `scripts/aws-server-role-setup.sh <server>` (re-attaches the profile), then wait a few minutes: the agent retries on its own.
2. ```sh
   aws ssm start-session --region <region> --target <instance-id>
   ```
   Sessions start as `ssm-user`, which has sudo.

## 3. After getting in

1. Fix whatever broke `raszio` (usually: `sudo -u raszio` checks, `/etc/sudoers.d/90-operator`, `~raszio/.ssh/authorized_keys`).
2. From the laptop: `make provision HOST=<server>` (as `raszio`) restores the Operator's keys and sudo, and re-locks.
3. `make verify HOST=<server>`.
4. Remove any temporary security-group rule you added.

Never put a key back in `~ec2-user/.ssh/authorized_keys` as a fix: the next `make provision` removes it.
