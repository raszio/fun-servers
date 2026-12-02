# Provision a Server

Ansible (`ansible/`) sets up the Operator user, Docker + compose plugin, 1 GB swap, kernel settings, dnf-automatic, the weekly image prune, the daily App log cleanup and App state backups (at shutdown and daily; needs the instance role from `scripts/aws-server-role-setup.sh <server>` first), then locks SSH to the Operator (removes the SSH keys of `ec2-user` and `root`). It never restarts dockerd, so running containers stay up. Example: `fun-gru1`.

The lock only happens on a run connected as `raszio` after it has checked `sudo -n true`, so the run that locks `ec2-user` has just proven the Operator's way in. If `raszio` ever can't get in: [Break-glass access](break-glass.md).

1. Start the Server (n8n form) and wait until its DNS name points at it.
   Check: `dig +short fun-gru1.davi.dev.br` matches the instance's public IP.
   While the DNS name isn't set up yet, add `ARGS="-e ansible_host=<the name that does point at it>"` to every `make` below (fun-gru1 today: `ARGS="-e ansible_host=cs.davi.dev.br"`). Never point it at a name you haven't checked: `fun-gru1.davi.dev.br` currently resolves to an unrelated host via a wildcard.
2. `make deps` (once per laptop).
3. **First run only**, on a fresh Server: `make bootstrap HOST=fun-gru1`. It runs the playbook as `ec2-user` (creates `raszio`), then again as `raszio`, which locks `ec2-user`. After that `ec2-user` can't SSH in, so `make bootstrap` fails on that Server by design: never use it again there. fun-gru1 is past this step.
4. Every later run, as `raszio`: `make check HOST=fun-gru1` (shows drift), then `make provision HOST=fun-gru1`.
   A second run right after must report `changed=0`.
5. `make verify HOST=fun-gru1`: asserts on the Server that all of the above holds, the App state backup units and the instance role scope (role from `scripts/aws-server-role-setup.sh`), including (from the laptop) that SSH as `raszio` works and SSH as `ec2-user` and `root` is refused.
6. From now on: `ssh raszio@fun-gru1.davi.dev.br`.
