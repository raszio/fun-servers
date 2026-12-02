# Provision a Server

Ansible (`ansible/`) sets up the Operator user, Docker + compose plugin, 1 GB swap, kernel settings, dnf-automatic, the weekly image prune and the daily App log cleanup. It never restarts dockerd, so running containers stay up. Example: `fun-gru1`.

1. Start the Server (n8n form) and wait until its DNS name points at it.
   Check: `dig +short fun-gru1.davi.dev.br` matches the instance's public IP.
   While the DNS name isn't set up yet, add `ARGS="-e ansible_host=<the name that does point at it>"` to every `make` below (fun-gru1 today: `ARGS="-e ansible_host=cs.davi.dev.br"`). Never point it at a name you haven't checked: `fun-gru1.davi.dev.br` currently resolves to an unrelated host via a wildcard.
2. `make deps` (once per laptop).
3. First run on a fresh Server, as `ec2-user`: `make bootstrap HOST=fun-gru1`
4. Every later run, as `raszio`: `make check HOST=fun-gru1` (shows drift), then `make provision HOST=fun-gru1`.
   A second run right after must report `changed=0`.
5. `make verify HOST=fun-gru1`: asserts on the Server that all of the above holds.
6. From now on: `ssh raszio@fun-gru1.davi.dev.br`.
