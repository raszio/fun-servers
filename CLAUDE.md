# Notes for agents working in this repo

- This repo is PUBLIC. Never commit secrets, AWS account IDs, instance IDs, IP addresses or the SSH allowlist. `scripts/check-repo.sh` enforces part of this; the rest is on you.
- Vocabulary is defined in GLOSSARY.md (Operator, Server, Platform, App). Use those terms exactly. There are no Clients here.
- Conventions mirror client-servers (`../client-servers`), except where docs/adr/ says otherwise. Read docs/adr/ before proposing structural changes (push deploys from the laptop, existing AWS account, no fixed IP, two fun buckets, lift-and-shift first).
- Never decrypt, print, or commit plaintext secrets. `*.sops.env` must stay encrypted; edit them only via `sops`.
- Server name == folder name == Ansible host == DNS label (`fun-<iata><n>`, e.g. `fun-gru1` at `fun-gru1.davi.dev.br`). Always address a Server by DNS name: its IP changes on every start.
- Nothing deploys on merge. Deploys are pushed by the Operator from the laptop (ADR 0001).
- Legacy root files (`deploy.sh`, `setup.sh`, `docker-compose.yml`, `.env.example`, `server.cfg`) stay until the cs16 cutover. Don't edit or lint them.
- Run `make lint` before proposing a commit.
- Runbooks in docs/runbooks/ are numbered command lists for an Operator under stress: keep them short and exact.

## Agent skills

### Issue tracker

Issues live in GitHub Issues for raszio/cs16-server (via the `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary: needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
