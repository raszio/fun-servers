# fun-servers

Infrastructure-as-code for the Operator's own game and hobby Servers: the "fun" sibling of client-servers, with the same layout and vocabulary but a lighter threat model (no Clients, no business data, downtime is acceptable). Vocabulary: [GLOSSARY.md](GLOSSARY.md). Why things are this way: [docs/adr/](docs/adr/).

This repo is **public**: no secrets in plaintext, and no account IDs, instance IDs or IP addresses. `make lint` and CI refuse them.

```
ansible/          provisioning + hardening (run from your laptop)
templates/        skeletons for a new Server / App
servers/<name>/   one folder per Server: server.yml, apps/<app>/
scripts/          Operator scripts (laptop): deploy, status/stop, AWS setup, repo checks
docs/adr/         decisions
docs/runbooks/    step-by-step procedures
```

Servers are provisioned from this repo with Ansible ([runbook](docs/runbooks/provision-server.md)) and Apps are deployed from it with `make deploy` ([runbook](docs/runbooks/deploy-app.md)). Players join `cs.davi.dev.br` (a CNAME to the Server's own name).

## How it works

```
 you ── PR ──▶ GitHub (CI: lint only) ── merge ──▶ main
  │
  └── when you choose (ADR 0001): decrypt on laptop ── SSH push ──▶ Server ── docker compose up
                                                                    │
 n8n form ── start instance + update Cloudflare DNS (ADR 0003) ─────┘
```

- **Servers** are declared in `servers/<server>/server.yml`: provider, region, size, OS, DNS name, how it starts, expected firewall. Real identifiers (account, instance, IPs, SSH allowlist) stay out of the repo.
- **Apps** live in `servers/<server>/apps/<app>/`, one folder per App with everything it owns.
- **Deploys** are pushed from the Operator's laptop over SSH, only when the Operator runs them ([ADR 0001](docs/adr/0001-push-deploys-from-the-operator-laptop.md)), so a merge never restarts a game mid-match. There is no agent on the Server and no deploy repo.
- **Secrets**: SOPS + age. `*.sops.env` files are encrypted for the operator and recovery keys only (`.sops.yaml`); Servers hold no age key. Edit with `sops <file>`.
- **Start/stop**: a Server is mostly stopped and has no fixed IP. An n8n form starts it and points its DNS name at the new IP ([ADR 0003](docs/adr/0003-no-fixed-ip-started-on-demand.md)). Always use the DNS name.
- **Content**: custom maps and sounds aren't in images. They live in the assets bucket and deploy mirrors them to the Server ([runbook](docs/runbooks/app-content.md)).
- **Storage**: a public fun assets bucket (fastdl content) and a private, versioned fun backups bucket (App state), never the business buckets ([ADR 0004](docs/adr/0004-public-assets-and-private-backups-buckets.md)). App state (cs16 bans and stats) lives in `state/` next to the App on the Server, is backed up at shutdown and daily, and is restored by deploy onto a rebuilt Server ([deploy runbook](docs/runbooks/deploy-app.md)).
- **Rollback**: `git revert`, then deploy again.

## Servers

| Server | Where | DNS | Apps |
|---|---|---|---|
| fun-gru1 | AWS sa-east-1, t3.micro, Amazon Linux 2023 | `fun-gru1.davi.dev.br` | cs16 (UDP 27015, `cs.davi.dev.br`); zerotier (UDP 9993: the controller of the players' WC3 virtual LAN, [ADR 0007](docs/adr/0007-self-hosted-zerotier-controller-app.md)) |

## Runbooks

- [Provision a Server](docs/runbooks/provision-server.md)
- [Deploy an App, status, stop](docs/runbooks/deploy-app.md)
- [App content: add a map, the assets bucket](docs/runbooks/app-content.md)
- [Fastdl: the CloudFront distribution players download maps from](docs/runbooks/fastdl.md)
- [Cutover of cs.davi.dev.br to the cs16 App](docs/runbooks/cutover-cs16.md) (issue #7, done 2026-12-02)
- [Upgrade cs16 to ReHLDS: test-port trial, then switch](docs/runbooks/upgrade-cs16.md) (issue #10)
- [ZeroTier: the players' WC3 virtual LAN](docs/runbooks/zerotier.md) (setup, approve players, rules, troubleshooting)
- [Break-glass access](docs/runbooks/break-glass.md) (when `raszio` can't SSH in)

## First-time setup

Laptop tools: `git`, `sops`, `age`, `aws` CLI, `ansible` (+ `shellcheck`, `yamllint`, `ansible-lint` for `make lint`).

1. **age keys.** The same operator and recovery keys as client-servers. Their public keys are already in `.sops.yaml`; your private working key is at `~/.config/sops/age/keys.txt`.
2. **AWS.** An AWS CLI profile for the account the fun Servers run in ([ADR 0002](docs/adr/0002-existing-aws-root-account.md)). Account and instance IDs stay in that profile, never in this repo. Once (re-runnable): `scripts/aws-backups-bucket-setup.sh` (private backups bucket), then `scripts/aws-server-role-setup.sh <server>` per Server (instance role: its own backups prefix + SSM).
3. **GitHub.** Branch protection on `main`: require the `validate` check.
4. `make lint` before every commit.
