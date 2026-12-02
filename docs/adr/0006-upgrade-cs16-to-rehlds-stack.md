# Upgrade cs16 to the ReHLDS stack, after a test-port trial

The cs16 App moves from its 2013-era stack (Steam HLDS build 8684, Metamod 1.20, AMX Mod X 1.8.2, dproto, PODBot mm V3B22, all from the pinned `cajuclc/cstrike-docker` image) to **ReHLDS + ReGameDLL_CS + Metamod-R + AMX Mod X 1.10 + Reunion**. **PODBot stays** if it passes the trial, else YaPB replaces it. **ReAPI is not added**: no plugin we run needs it. Nothing switches until a test-port deploy passes the checklist below (issue #9). The lift-and-shift that had to come first (ADR 0005) is done.

Evaluated 2026-12-02 against upstream GitHub releases and a read-only look at the running container.

## Why

- **Everything we run now is dead upstream.** AMX Mod X 1.8.2 and Metamod 1.20 are from 2013. dproto is closed-source and abandoned, and works only on the original engine. HLDS build 8684 gets no fixes. The Re* projects are maintained: ReHLDS 3.15 and ReGameDLL 5.30 (May 2026, both now MIT), Metamod-R 1.3.0.149, AMX Mod X 1.10 dev builds (the latest in Nov 2026).
- **Security.** The ReHLDS release notes list fixes for remotely triggered exploits (malformed userinfo, out-of-bounds writes) that the Steam HLDS build we run still has. The Server is public on UDP 27015.
- **Reunion now has a real distribution channel.** It continues dproto, is open source (GPL-3.0, `rehlds/ReUnion`) and ships signed GitHub releases. That replaces the forum-only, closed binaries that used to be the main argument against it. Non-Steam support stays possible, and it is required.
- **Cost is small.** Same base files, same ports, same compose and state layout. The Re* binaries replace files in place. RAM use is about the same as the current container (~130 MiB of its 384m limit), which fits the t3.micro.

Not chosen: staying on the current image (more unpatched exploits every year, and no path off dproto). Building a new base from SteamCMD (a bigger change with a different engine build, and nothing it gives us that ReHLDS doesn't). Third-party ReHLDS images (`eallion/csserver`, `LibreTurks/gameserver-hl`, `artkirienko/rehlds`): none is official, several are stale, and we would still re-pin and audit them. The pinned base we already trust is a better starting point.

## Components and pins (at evaluation time; re-check when porting)

| Component | Now | Target | Notes |
|---|---|---|---|
| Engine | Steam HLDS 8684 | ReHLDS 3.15.0.896 | Release zip ships with a GPG signature (`.asc`). |
| Game DLL | Valve `cs.so` | ReGameDLL_CS 5.30.0.814 | Not binary-compatible with Valve's `cs.so`. Only signature-scanning plugins (Orpheu) care, and we run none. |
| Metamod | Metamod 1.20 | Metamod-R 1.3.0.149 | Works on HLDS and ReHLDS. Last release Apr 2024, repo still active. |
| AMX Mod X | 1.8.2 | 1.10.0 git build, pinned (5490 at evaluation) | Upstream still marks 1.10 builds as pre-release. The only stable is 1.9.0.5303, a frozen branch. 1.10 is what the Re* ecosystem tests against. We pin one build and test it. Fallback: 1.9.0.5303. |
| Non-Steam | dproto | Reunion 0.2.0.25 (stable) | Needs ReHLDS API ≥ 3.10. 0.2.0.34 is a pre-release (compat fixes for older Reunion IDs) and doesn't matter for us, since we never ran Reunion. Its SmartSteamEmu3 support was removed (rare client). |
| Bots | PODBot mm V3B22 | PODBot mm V3B22, fallback YaPB 4.4.957 | No upstream statement either way for PODBot under ReGameDLL/Metamod-R. YaPB (a PODBot fork, maintained) explicitly supports ReHLDS + ReGameDLL. |
| ReAPI | — | not added | Only needed by plugins that use it. |

## Plugin compatibility (what the running container actually loads)

Metamod `plugins.ini` loads AMX Mod X, dproto and PODBot mm. AMX modules: `fun`, `cstrike`, `csx` (explicit) plus auto-loaded dependencies. AMX plugins are all stock, with no third-party ones:

| Plugin / module | Under the target stack | Action |
|---|---|---|
| dproto (Metamod) | Doesn't work on ReHLDS | Replaced by Reunion (first line of Metamod `plugins.ini`). |
| PODBot mm (Metamod) | Unverified, likely works (uses only Metamod/engine APIs) | Trial. If it fails: YaPB, which can import PODBot waypoints. |
| `admin`, `admincmd`, `adminhelp`, `adminslots`, `multilingual` | Stock in 1.10 | Use 1.10's builds. `users.ini` format is unchanged. |
| `menufront`, `cmdmenu`, `plmenu`, `mapsmenu`, `pluginmenu` | Stock in 1.10 | `maps.ini` unchanged. |
| `adminchat`, `antiflood`, `scrollmsg`, `imessage`, `adminvote` | Stock in 1.10 | — |
| `nextmap`, `mapchooser`, `timeleft` (map vote) | Stock in 1.10 | `mapcycle.txt` unchanged. |
| `pausecfg`, `statscfg`, `statsx` + module `csx` (csstats) | Stock in 1.10. The `csstats.dat` format is unchanged (`RANK_VERSION 11` in 1.8.2 and current master) | Keep `amxx.cfg` csstats settings (`csstats_rank 1` = by SteamID, `csstats_maxsize 3500`, `csstats_rankbots 0`) and `stats.ini`. |
| modules `fun`, `cstrike` | Stock in 1.10, work with ReGameDLL | — |

## Risks

- **Non-Steam players get new SteamIDs, once.** Reunion hashes non-Steam IDs differently from dproto, and its FAQ says the same salt doesn't give the same ID. Their csstats rank restarts. Old entries age out under `csstats_maxsize`. Any ban by SteamID on a non-Steam player stops matching, so re-ban by IP if needed. Steam players, including the Operator's admin entry, keep their real SteamID: unaffected.
- **Reunion needs a `SteamIdHashSalt`, and it is a secret.** Without it, anyone can pose as another non-Steam player's ID. That means a new key in `secrets.sops.env` and a rendered `reunion.cfg`, like `server.cfg` (a `deploy.sh` change).
- **AMX Mod X 1.10 is a pre-release by label.** Mitigation: pin one build by URL and checksum, test it, keep 1.9.0.5303 as fallback.
- **PODBot is unmaintained.** It may misbehave under ReGameDLL in ways a short test misses, for example bot buying or round logic. YaPB is the ready fallback.
- **ReGameDLL default cvars differ slightly from Valve's.** It reads its own `game.cfg`. Our `server.cfg` sets the gameplay cvars we care about. Check that nothing else changed in play (e.g. `mp_buytime 0.25`, `mp_freezetime 0`).
- **Side-by-side test on a t3.micro:** two HLDS containers plus bots. About 130 MiB each against ~490 MiB available plus 1 GiB swap: OK for a short test with few bots, not for a full match on both.

## Follow-up: test-port plan (not done here)

**Image.** Keep `FROM` the same pinned base digest, so the stock game files stay what we tested. Add a builder stage (also pinned by digest) that downloads each release asset from GitHub by exact version and checks its SHA-256 in the Dockerfile (and the `.asc` where upstream signs). Then overlay:

- ReHLDS `bin/linux32/*` over `/home/steam/cstrike/`.
- ReGameDLL `cs.so` (plus the other `cstrike/` files its zip ships) into `cstrike/`.
- Metamod-R `metamod_i386.so`, and the `gamedll_linux` path in `liblist.gam` pointed at it.
- AMX Mod X 1.10 base + cstrike tarballs over `addons/amxmodx/`.
- Reunion `reunion_mm_i386.so`.

Then delete `addons/dproto` and `dproto.cfg`. Move the configs we rely on into the repo, so they no longer come from the base image: Metamod `plugins.ini`, AMX `plugins.ini`/`modules.ini`/`amxx.cfg`/`stats.ini`. Render `reunion.cfg` with the salt in `deploy.sh`. While there, make `addons/podbot` writable by `steam`: today the logs show "Couldn't save Visibility Table / Experience Data", because files there are root-owned.

**Deploy.** `make deploy HOST=fun-gru1 APP=cs16 DEPLOY_ARGS="--name cs16-test --port 27016"` from a branch. Copy (never move) `cs16/state/csstats.dat` into `cs16-test/state/` on the Server before the test. Afterwards, remove `cs16-test` and its backup prefix.

**Checklist** (all on port 27016):

- [ ] `meta list`: Reunion, AMX Mod X, PODBot (or YaPB) all `RUN`. `amxx version` shows the pinned build. `version` shows ReHLDS.
- [ ] Steam client joins. `status` shows the real `STEAM_0:X:Y`.
- [ ] Non-Steam client (protocol 48, and 47 if anyone still uses it) joins and gets a stable ID across reconnects.
- [ ] AMX admin: the Operator, by SteamID + `_pw`, gets `amxmodmenu`, kicks a bot, changes map. Without `_pw`: no rights.
- [ ] Stats: the copied `csstats.dat` loads (`/rank` and `/top15` show existing Steam players). After a map change the file is rewritten and still loads on restart. `statsx` HUD shows at round end.
- [ ] Map vote: `mapchooser` vote near the end of the timelimit, `amx_votemap` and the maps menu list `maps.ini`, `nextmap`/`timeleft` correct.
- [ ] Bots: `pb add` (or YaPB) fills teams, bots buy, move on waypoints and plant/defuse. No crash over a few map changes.
- [ ] fastdl: a client without a custom map (e.g. `35hp_2`) downloads it from `sv_downloadurl` over HTTP, not from the game server.
- [ ] Bans: `banid`/`writeid` writes `state/banned.cfg`. `listip`/`writeip` the same.
- [ ] Memory: `docker stats` stays well under the 384m limit with bots in.
- [ ] Then switch `cs16` (normal deploy), and keep the previous commit for `git revert`.

## Consequences

- dproto, Metamod 1.20 and AMX Mod X 1.8.2 go away. Future plugins target AMX Mod X 1.10 (and ReAPI if one ever needs it).
- The image comment and `Dockerfile` stop describing the legacy stack. The base digest stays pinned only for the stock game files.
- A new secret (`REUNION_SALT` or similar) joins `secrets.sops.env`.
- Non-Steam players' IDs change once at the switch: announce it.

## Operator decisions (2026-12-02)

The server is mostly for friends, so keep it simple:

- A one-time reset of non-Steam players' stats and SteamID bans at the switch is acceptable; a word to the friends is enough.
- A pinned AMX Mod X 1.10 build is fine even though upstream still calls it a pre-release.
- If PODBot misbehaves under ReGameDLL, switch to YaPB.
- Which non-Steam clients (protocol 47/48, emulator) the friends use is not known yet. Find out before the trial, because Reunion dropped SmartSteamEmu3.
