# ZeroTier: the players' virtual LAN for WC3 (App zerotier)

The `zerotier` App on fun-gru1 is the controller of a private ZeroTier network named `wc3` ([ADR 0007](../adr/0007-self-hosted-zerotier-controller-app.md), spec issue #15). Players' devices join it with the standard ZeroTier client and the Operator approves each one. The Server itself never joins. The controller runs only while fun-gru1 does: **start the Server for every session.** All `make zt` commands run on the laptop and need the Server running with `DNS ok`.

Laptop: `export AWS_PROFILE=<fun account profile>`. **The network ID never goes into this repo** (it is public): keep it in your notes and the friends' guide. Below, `<nwid>` is the network ID, `<device-id>` the 10 hex characters a device shows in `zerotier-cli info` (3rd field), and names are `<person>-<device>`, lowercase (`davi-laptop`, `joao-pc`). `zerotier-cli` on a player's device: Windows, an **Administrator** prompt; Linux/macOS, `sudo zerotier-cli`.

## 1. First-time setup

1. Start fun-gru1 with the n8n form. `make status HOST=fun-gru1` → `running`, `DNS ok`.
2. Open UDP 9993 in the security group, by hand (never a host firewall). AWS console, sa-east-1: EC2 → Instances → the instance tagged Name `cs16` → Security → security group `cs16` → Edit inbound rules → Add rule: Custom UDP, port `9993`, source `0.0.0.0/0`, description `zerotier` → Save. Check (as in [cutover step 4](cutover-cs16.md)):
   ```sh
   sg=$(aws ec2 describe-instances --region sa-east-1 --filters Name=tag:Name,Values=cs16 Name=instance-state-name,Values=pending,running,stopping,stopped \
     --query 'Reservations[].Instances[].SecurityGroups[?GroupName==`cs16`].GroupId' --output text)
   aws ec2 describe-security-groups --region sa-east-1 --group-ids "$sg" \
     --query 'SecurityGroups[].IpPermissions[].[IpProtocol,FromPort,length(IpRanges)]' --output text
   ```
   Expected: `udp 9993 1` next to `udp 27015 1` and the SSH rule(s). `firewall:` in `servers/fun-gru1/server.yml` already lists it.
3. `make provision HOST=fun-gru1` (`fun-app-state` must know whole-directory state, issue #16).
4. `make deploy HOST=fun-gru1 APP=zerotier`. `make status HOST=fun-gru1` lists `zerotier-controller-1` `Up`.
5. `make zt HOST=fun-gru1 CMD=status` → `controller: up (address ..., version 1.14.2, online)` and `network wc3: not on the controller`. `OFFLINE` instead of `online`: step 2.
6. `make zt HOST=fun-gru1 CMD=apply` → `created network wc3: <nwid>`. Write the ID down (not in the repo). Run it again: `already matches`.
7. Your laptop: install ZeroTier (zerotier.com/download), then `sudo zerotier-cli join <nwid>` → `200 join OK`, and `sudo zerotier-cli info` → `200 info <device-id> <version> ONLINE`.
8. `make zt HOST=fun-gru1 CMD=members` → your device on a `!` line, `WAITING`. Then `make zt HOST=fun-gru1 CMD="authorize <device-id> davi-laptop"`.
   Within a minute `sudo zerotier-cli listnetworks` → `... wc3 ... OK PRIVATE ... <ZeroTier IP>/24`.
9. A second device (e.g. a Windows PC in the house): install ZeroTier, join `<nwid>`, authorize it as in step 8 (`davi-desktop`). On Windows also apply the firewall profile and interface metric fixes (section 4, steps 5-6).
10. Ping: from one device, `ping <the other's ZeroTier IP>` (the `IP` column of `members`). It must answer. `zerotier-cli peers`: the other device's row should say `DIRECT`.
11. WC3 1.29.1.9160 on both: Local Area Network → Create Game on one; the other sees it in the list, joins, and the game starts.
12. Stop/start keeps the network: `make stop HOST=fun-gru1`, start it with the n8n form, `make status HOST=fun-gru1` → `DNS ok`. `make zt HOST=fun-gru1 CMD=status` shows the **same** `<nwid>`, and `members` still lists both devices as approved. Backup is there: `aws s3 ls --recursive s3://fun-backups-sa-east-1/fun-gru1/zerotier/state/` lists `identity.secret`, `authtoken.secret` and `controller.d/...`.
13. Only now publish the pt-BR friends' guide (outside the repo: it holds the network ID) and send players its link.

## 2. Day to day

1. Start fun-gru1 with the n8n form; `make status HOST=fun-gru1` → `DNS ok`.
2. `make zt HOST=fun-gru1 CMD=status` → `controller: up`, `network wc3: <nwid>, N of M members online`.
3. A new player: they join `<nwid>` and send their device ID. `make zt HOST=fun-gru1 CMD=members` shows it on a `!` line; then `make zt HOST=fun-gru1 CMD="authorize <device-id> <person>-<device>"`. Each device is a member, including each PC in the house.
4. Who is connected: `make zt HOST=fun-gru1 CMD=members`. `LAST SEEN` is `online, 5s ago`, `online (relayed)` (no direct path to the controller; still fine) or `offline` (lags ~8 min after a device goes away).
5. Cut a device off: `make zt HOST=fun-gru1 CMD="deauthorize <device-id>"`. It stays listed as `no (deauthorized)` with its name and IP; `authorize` it again to let it back in.
6. Fix a name: `make zt HOST=fun-gru1 CMD="rename <device-id> <person>-<device>"`.
7. Forget a device: the player runs `zerotier-cli leave <nwid>` first, then `make zt HOST=fun-gru1 CMD="remove <device-id>"`. Removed while still joined, it comes back within a minute as `WAITING`.
8. After the session: `make stop HOST=fun-gru1` (state is backed up at shutdown).

## 3. Change the flow rules (e.g. another game)

The rules allow only TCP/UDP 6112 (WC3), ICMP and ARP. Everything is in `servers/fun-gru1/apps/zerotier/network.json`: `rulesSource` is the readable source, `rules` is what the controller enforces.

1. Edit `rulesSource` (add e.g. `accept ipprotocol udp and dport 27015;`, always before the final `drop;`), then put the compiled JSON in `rules`: ZeroTier's `rule-compiler` at tag 1.14.2, `node cli.js <file>.rules`. By hand: copy an existing 3-entry block (`MATCH_IP_PROTOCOL` 6 = TCP, 17 = UDP; `MATCH_IP_DEST_PORT_RANGE` or `MATCH_IP_SOURCE_PORT_RANGE` with `start`/`end`; `ACTION_ACCEPT`) and keep `{"type": "ACTION_DROP"}` last. Rules are stateless: add both `dport` and `sport`.
2. `make lint`, commit (PR as usual).
3. Server running: `make zt HOST=fun-gru1 CMD=apply` → `updated network wc3 (<nwid>): revision X -> Y`. No deploy needed; members pick the rules up within a minute.
4. Rollback: `git revert <commit>`, then step 3 again.

## 4. Troubleshooting ("I can't see the game")

1. Controller: `make zt HOST=fun-gru1 CMD=status`.
   `✗ controller: down` → `make status HOST=fun-gru1`, then `make deploy HOST=fun-gru1 APP=zerotier`; logs: `ssh raszio@fun-gru1.davi.dev.br docker logs zerotier-controller-1`.
   `OFFLINE` → UDP 9993 isn't open: section 1, step 2.
   `network wc3: not on the controller` with members expected → `state/` was lost or not restored: don't `apply` before checking the backups bucket (section 1, step 12).
2. Member: `make zt HOST=fun-gru1 CMD=members`. `WAITING` or `no (deauthorized)` → `authorize`. Not listed → they joined another ID. `offline` → their ZeroTier service isn't running or not joined.
3. Player's `zerotier-cli info` → `200 info <device-id> <version> ONLINE`. `OFFLINE`: their network blocks outgoing UDP. `TUNNELED`: works over ZeroTier's TCP relay, expect lag.
4. Player's `zerotier-cli listnetworks`, status column: `OK` (and an IP at the end) is right. `ACCESS_DENIED`: not approved (step 2). `REQUESTING_CONFIGURATION`: the controller is unreachable (fun-gru1 stopped?). `NOT_FOUND`: wrong ID: `zerotier-cli leave <id>`, join `<nwid>`.
5. Player's `zerotier-cli peers`, the row of the host's device ID: `DIRECT` (path shows ip/port) is right. `RELAY` (no path, latency -1): traffic bounces through ZeroTier's roots, usually strict NAT on one side. It works with lag; trying from another network (a phone hotspot) tells which side.
6. `ping <host's ZeroTier IP>` from the player. No answer with `OK` and `DIRECT` → the host's Windows firewall: next step.
7. Windows, every player and the host, Administrator PowerShell, set the ZeroTier network's firewall profile to Private:
   ```powershell
   Get-NetConnectionProfile | Where-Object InterfaceAlias -like 'ZeroTier*' | Set-NetConnectionProfile -NetworkCategory Private
   Get-NetConnectionProfile | Format-Table InterfaceAlias,NetworkCategory
   ```
   When Windows Firewall asks about `war3.exe` / `Frozen Throne.exe`, allow it with **Private** ticked.
8. Windows, still no game in the list: WC3 broadcasts only on the adapter with the lowest metric. Make it ZeroTier, then restart WC3:
   ```powershell
   Get-NetIPInterface -AddressFamily IPv4 | Where-Object InterfaceAlias -like 'ZeroTier*' | Set-NetIPInterface -InterfaceMetric 1
   Get-NetIPInterface -AddressFamily IPv4 | Sort-Object InterfaceMetric | Format-Table InterfaceAlias,InterfaceMetric,AutomaticMetric
   ```
   ZeroTier must be on top. Still nothing: disable the other adapters for the session.
9. Everyone on WC3 1.29.1.9160 with game port 6112 (Options → Gameplay); one WC3 per PC.
