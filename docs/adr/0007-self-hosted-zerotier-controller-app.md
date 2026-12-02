# A self-hosted ZeroTier controller runs as an App on fun-gru1

The Operator plays Warcraft III: The Frozen Throne 1.29.1 LAN games with friends in another city, while others play from the same house. WC3 1.29 finds LAN games by UDP broadcast to port 6112, so every player has to be on one virtual LAN. That LAN is a private ZeroTier network whose **controller** (the part that approves members, hands out IPs and pushes flow rules) is the `zerotier` App on fun-gru1, deployed with `make deploy` like cs16 and managed from the laptop with `make zt HOST=fun-gru1 CMD=...` (spec: issue #15). Players' ZeroTier clients still find each other through ZeroTier's public root servers, and game traffic goes peer to peer, never through fun-gru1.

## Considered options

- **my.zerotier.com** (ZeroTier's hosted controller): no Server needed, but the network, its members and its rules live in a third-party web account, outside git and outside the CLI. The free plan's limits and terms can change under us.
- **Custom planet or moons** (our own root servers): players would need a custom planet file or an `orbit` command, which breaks "install ZeroTier, join the ID". The public roots work and cost nothing.
- **A web GUI** (ztncui, ZeroUI): one more App, exposed, with its own login. Everything the Operator needs fits in a few `make zt` commands.
- **fun-gru1 as a member** of the network: not needed (the controller serves the network without joining it), and it would put the Server's sshd and game ports on friends' LAN.

## Decisions

- **The Server doesn't join.** The daemon gets no network to join: no TUN device, no `NET_ADMIN`, and players can't reach the Server through the tunnel.
- **Start fun-gru1 for every session.** The controller runs only while the Server does (ADR 0003): while it is stopped nobody can join, be approved or get a rules change, and already-joined members may keep working for a while, with no guarantee. The Operator starts the Server with the n8n form before every session, as for cs16. Nothing keeps it up permanently.
- **UDP 9993 is open to anyone in the EC2 security group.** Players' clients reach the controller there. It is opened by hand with the AWS CLI ([runbook](../runbooks/zerotier.md); the security group is not automated) and listed in `firewall:` in `servers/fun-gru1/server.yml`. Never on a host firewall. The daemon also listens on TCP 9993 for its management API, which answers only loopback callers and is not opened in AWS: `make zt` calls it on the Server over SSH, with the token from `state/authtoken.secret`, which never leaves the Server.
- **Flow rules allow only WC3.** TCP and UDP 6112, ICMP and ARP pass; IPv6 and everything else is dropped, so friends can't reach each other's shares or RDP. Broadcast passes through the UDP 6112 rule. Rules are stateless, so replies from port 6112 pass by source port; a new TCP connection (SYN without ACK) is accepted only to port 6112, so binding source port 6112 reaches no other port. Adding a game is a rules edit, a commit and `make zt CMD=apply`.
- **`servers/fun-gru1/apps/zerotier/network.json` is the network's definition**: name, private flag, its private IP range (only there), and the rules. The controller enforces only `rules`, JSON from ZeroTier's official rule compiler; `rulesSource` is the readable source. `scripts/zerotier-rules.sh fun-gru1` compiles one into the other (the compiler pinned at tag 1.14.2 and checked by sha256, run in a node image pinned by digest) and records the pair in `rules.sha256`. `make lint` checks the record, so the two can't drift and CI needs neither node nor docker. Hand-written rule JSON is refused the same way.
- **The network ID stays out of git.** It is the controller's address plus a suffix, generated on first `apply`. `make zt CMD=status` prints it, `apply` finds the network by its committed name, and friends get it in a guide published outside this public repo.
- **State is the daemon's whole home directory**, one `./state` mount: identity, auth token and `controller.d/` (networks and members). It is backed up at shutdown and daily to the private backups bucket (ADR 0004) and restored by deploy onto an empty `state/`. Losing it means a new network ID and every player rejoining. The backup also carries files the daemon regenerates (`zerotier-one.pid`, `zerotier-one.port`, `metrics.prom`, `peers.d/`): harmless, since it rewrites the pid and port files on every start (verified with stale values), so `fun-app-state` stays generic and copies the whole directory.
- **The daemon runs as root, with `-U`.** The official image is pinned by digest. Its `entrypoint.sh` is replaced by `zerotier-one -U`: without `-U` the daemon chowns its whole home to the image's uid 999 and then fails to drop privileges anyway. With it, files stay owned as `fun-app-state` leaves them (uid 1000, mode 0700 on `state/`) or by root for files it creates, the daemon is PID 1 and stops cleanly. The image's healthcheck needs `entrypoint.sh`, so compose checks `/health` on loopback instead. Memory limit 64m (it uses ~10-16 MiB).

## Consequences

- One more open UDP port on fun-gru1, and one more App to deploy and keep state for.
- Joins, approvals and rules changes need fun-gru1 running. A session starts with the n8n form, then `make zt HOST=fun-gru1 CMD=status`.
- `remove` only forgets a member: a device that is still joined comes back within a minute, waiting for approval. `deauthorize` is the way to cut a device off.
- Windows players need two local fixes for WC3 (the ZeroTier network as a Private firewall profile, the ZeroTier adapter's interface metric lowered). They are in the friends' guide and the [runbook](../runbooks/zerotier.md).
- Players use ZeroTier's public roots: if those are down, so is the LAN.
