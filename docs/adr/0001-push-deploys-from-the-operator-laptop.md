# Deploys are pushed from the Operator's laptop

Unlike client-servers (pull-based agent, per-Server deploy repos, CI publish: its ADRs 0002 and 0008), the Operator deploys a Server by running a command on the laptop that pushes over SSH. There is no agent on the box, no deploy repo and no CI publish step; CI only lints. The reason is timing: a deploy happens only when the Operator chooses, so merging to `main` never restarts HLDS mid-match. SSH is already limited to the Operator's IPs, so a push path adds no new exposure.

## Considered options

- Pull-based agent as in client-servers: converges within minutes of a merge, which is the wrong thing for a game in progress, and it needs a deploy key, a timer and a per-Server age key on a box that is usually stopped.
- CI pushing over SSH: CI would need SSH keys and a route through an IP allowlist meant for the Operator only.

## Consequences

- `main` can be ahead of what runs. What is deployed is whatever the Operator last pushed.
- Secrets are decrypted on the laptop at deploy time, so `.sops.yaml` encrypts for the operator and recovery keys only. Servers hold no age key.
- A stopped Server can't be deployed to: start it first.
