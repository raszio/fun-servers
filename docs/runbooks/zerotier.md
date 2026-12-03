# ZeroTier: the players' virtual LAN for WC3 (App zerotier)

The `zerotier` App on fun-gru1 controls the private ZeroTier network `wc3` ([ADR 0007](../adr/0007-self-hosted-zerotier-controller-app.md), issue #15). The Operator approves each player's device. It works only while fun-gru1 runs: **start the Server for every session.**

Laptop: `export AWS_PROFILE=<fun account profile>`. Every `make zt` needs `make status HOST=fun-gru1` → `DNS ok`. **Never commit the network ID** (public repo): keep it in your notes and the friends' guide. `<nwid>`: network ID. `<device-id>`: 3rd field of `zerotier-cli info` on the device. Names: `<person>-<device>`, lowercase (`joao-pc`). `zerotier-cli` on a device: Windows, Administrator prompt; Linux/macOS, `sudo`.

## 1. First-time setup

1. Start fun-gru1 with the n8n form.
2. `make status HOST=fun-gru1` → `running`, `DNS ok`.
3. Open UDP 9993 (security group only, never a host firewall):
   ```sh
   sg=$(aws ec2 describe-instances --region sa-east-1 --filters Name=tag:Name,Values=cs16 Name=instance-state-name,Values=pending,running,stopping,stopped \
     --query 'Reservations[].Instances[].SecurityGroups[?GroupName==`cs16`].GroupId' --output text)
   aws ec2 authorize-security-group-ingress --region sa-east-1 --group-id "$sg" --protocol udp --port 9993 --cidr 0.0.0.0/0
   aws ec2 describe-security-groups --region sa-east-1 --group-ids "$sg" \
     --query 'SecurityGroups[].IpPermissions[].[IpProtocol,FromPort,length(IpRanges)]' --output text
   ```
   Expected: `udp 9993 1`, `udp 27015 1` and the SSH rule(s).
4. `make provision HOST=fun-gru1` (whole-directory state, issue #16).
5. `make deploy HOST=fun-gru1 APP=zerotier`.
6. `make status HOST=fun-gru1` → `zerotier-controller-1` `Up`.
7. `make zt HOST=fun-gru1 CMD=status` → `controller: up (... online)`, `network wc3: not on the controller`. `OFFLINE`: step 3.
8. `make zt HOST=fun-gru1 CMD=apply` → `created network wc3: <nwid>`. Write the ID down.
9. `make zt HOST=fun-gru1 CMD=apply` again → `already matches`.
10. Your laptop: install ZeroTier (zerotier.com/download).
11. `sudo zerotier-cli join <nwid>` → `200 join OK`.
12. `make zt HOST=fun-gru1 CMD=members` → your device on a `!` line, `WAITING`.
13. `make zt HOST=fun-gru1 CMD="authorize <device-id> davi-laptop"`.
14. Within a minute: `sudo zerotier-cli listnetworks` → `... wc3 ... OK PRIVATE ... <ZeroTier IP>/24`.
15. A second device (e.g. a Windows PC): steps 10-14 as `davi-desktop`, plus section 4, steps 7-8.
16. From one device: `ping <the other's ZeroTier IP>` (`IP` column of `members`) → replies.
17. WC3 1.29.1.9160 on both: Local Area Network → Create Game on one; the other sees it and joins.
18. `make stop HOST=fun-gru1`, start it with the n8n form, `make status HOST=fun-gru1` → `DNS ok`.
19. `make zt HOST=fun-gru1 CMD=status` → the **same** `<nwid>`; `members` → both devices approved.
20. `aws s3 ls --recursive s3://fun-backups-sa-east-1/fun-gru1/zerotier/state/` → `identity.secret`, `authtoken.secret`, `controller.d/...`.
21. Publish the pt-BR friends' guide (outside the repo: it holds the network ID) and send players its link.

## 2. Day to day

1. Start fun-gru1 with the n8n form.
2. `make zt HOST=fun-gru1 CMD=status` → `controller: up`, `network wc3: <nwid>, N of M members online`.
3. New device: the player joins `<nwid>` and sends you its device ID. Windows players: send them `wc3-zerotier.bat` (section 5); it joins and shows the ID.
4. `make zt HOST=fun-gru1 CMD=members` → it is on a `!` line.
5. `make zt HOST=fun-gru1 CMD="authorize <device-id> <person>-<device>"`.
6. Who is on: `make zt HOST=fun-gru1 CMD=members`. `offline` lags ~8 min; `online (relayed)` is fine.
7. Cut a device off: `make zt HOST=fun-gru1 CMD="deauthorize <device-id>"` (`authorize` lets it back).
8. Fix a name: `make zt HOST=fun-gru1 CMD="rename <device-id> <person>-<device>"`.
9. Forget a device: the player runs `zerotier-cli leave <nwid>`, then `make zt HOST=fun-gru1 CMD="remove <device-id>"`.
10. After the session: `make stop HOST=fun-gru1`.

## 3. Change the flow rules (e.g. another game)

1. Edit `rulesSource` in `servers/fun-gru1/apps/zerotier/network.json`, before the final `drop;` (e.g. `accept ipprotocol udp and dport 27015;`).
2. `scripts/zerotier-rules.sh fun-gru1` → `compiled N rules` (needs docker and curl).
3. `make lint`.
4. Commit and merge (PR as usual).
5. `make zt HOST=fun-gru1 CMD=apply` → `updated network wc3 (<nwid>): revision X -> Y`.
6. Rollback: `git revert <commit>`, then step 5.

## 4. Troubleshooting ("I can't see the game")

1. `make zt HOST=fun-gru1 CMD=status`:
   - `✗ controller: down` → `make deploy HOST=fun-gru1 APP=zerotier`; logs: `ssh raszio@fun-gru1.davi.dev.br docker logs zerotier-controller-1`.
   - `OFFLINE` → section 1, step 3.
   - `not on the controller` but players had joined → `state/` was lost: check the bucket (section 1, step 20) before any `apply`.
2. `make zt HOST=fun-gru1 CMD=members`: `WAITING` or `no (deauthorized)` → `authorize`. Not listed → wrong network ID. `offline` → ZeroTier not running on the device.
3. Player: `zerotier-cli info` → `ONLINE`. `OFFLINE`: their network blocks outgoing UDP. `TUNNELED`: works, with lag.
4. Player: `zerotier-cli listnetworks` → `OK` and an IP. `ACCESS_DENIED`: step 2. `REQUESTING_CONFIGURATION`: fun-gru1 stopped? `NOT_FOUND`: `zerotier-cli leave <id>`, join `<nwid>`.
5. Player: `zerotier-cli peers`, the host's row → `DIRECT`. `RELAY`: works, with lag (strict NAT; try a phone hotspot).
6. Player: `ping <host's ZeroTier IP>` → replies. No reply: step 7 on the host.
7. Windows, everyone, Administrator PowerShell (Private firewall profile):
   ```powershell
   Get-NetConnectionProfile | Where-Object InterfaceAlias -like 'ZeroTier*' | Set-NetConnectionProfile -NetworkCategory Private
   ```
   When Windows Firewall asks about `war3.exe` / `Frozen Throne.exe`: allow, **Private** ticked.
8. Windows, still no game: WC3 broadcasts only on the lowest-metric adapter. Administrator PowerShell, then restart WC3:
   ```powershell
   Get-NetIPInterface -AddressFamily IPv4 | Where-Object InterfaceAlias -like 'ZeroTier*' | Set-NetIPInterface -InterfaceMetric 1
   ```
   Still nothing: disable the other adapters for the session.
9. Everyone on WC3 1.29.1.9160, game port 6112 (Options → Gameplay), one WC3 per PC.

## 5. Windows players: wc3-zerotier.bat

`servers/fun-gru1/players/wc3-zerotier.bat`: double-click, "Yes" to Administrator. Installs ZeroTier (winget), joins, shows and copies the device ID, waits for `authorize`, then section 4 steps 7-8 plus a firewall rule for TCP/UDP 6112. Safe to run again. The repo copy has `__NETWORK_ID__` (`make lint` refuses a real ID).

1. `make zt HOST=fun-gru1 CMD=status` → `<nwid>`.
2. `sed 's/__NETWORK_ID__/<nwid>/' servers/fun-gru1/players/wc3-zerotier.bat > ~/wc3-zerotier/wc3-zerotier.bat`
3. Send that copy to the player (WhatsApp, as a file). Then section 2, steps 4-5.
4. Linux player (Wine): `sudo ip route add 255.255.255.255/32 dev <zt interface>` each session (WC3's search goes out the default route otherwise); Wi-Fi LAN games disappear meanwhile.
