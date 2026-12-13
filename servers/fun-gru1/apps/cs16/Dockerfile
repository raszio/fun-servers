# App cs16 image: ReHLDS + ReGameDLL_CS + Metamod-R + AMX Mod X 1.10 + Reunion + PODBot (ADR 0006), on the
# stock game files of the legacy base image. Everything is pinned so a rebuild runs exactly what was tested:
# images by digest (never a tag), releases by exact version + SHA-256 below, plus the upstream GPG signature
# where there is one. GPG-verified: ReHLDS and ReGameDLL (rehlds-release-key.asc, fingerprint in the ReHLDS
# README). SHA-256 only: Metamod-R signs no release; Reunion signs only its newer pre-release, not the stable
# REUNION_VERSION pinned here; amxmodx.org publishes neither signatures nor checksums. Those SHA-256 pins are
# trust-on-first-use: they prove the bytes have not changed since we pinned them, not who built them.
# Bump a pin on purpose: version and checksum together, then re-run the ADR 0006 checklist.
# Advanced Quake Sounds (AQS, MIT) is one source file pinned by git commit + SHA-256, compiled in stage 2 with the
# pinned AMX Mod X's own amxxpc. Its config is addons/amxmodx/configs/AQS.ini; its sounds are App content
# (sound/gg/ in the assets bucket, built by the cstrike-sounds-gg repo: docs/runbooks/app-content.md).

# Stage 1: download and verify the releases, laid out like /home/steam/cstrike. A wrong checksum or
# signature fails the build. AMX Mod X 1.10 has no stable release: one git build is pinned (ADR 0006).
FROM alpine@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS releases
RUN apk add --no-cache curl gnupg
ARG REHLDS_VERSION=3.15.0.896
ARG REHLDS_SHA256=997baeb7ef3842dab3e034d82dc651ebfe560c23b158adce660a6b97976b4e2b
ARG REGAMEDLL_VERSION=5.30.0.814
ARG REGAMEDLL_SHA256=457f5c96a4d10280fcad47f106cbd5be86363a47df1ccab91c514e9d1bc6fd18
ARG METAMOD_VERSION=1.3.0.149
ARG METAMOD_SHA256=ede7f59c4e0220afe8c02aa348a130cce527f87d36ffdb674e37a501ce57be94
ARG AMXX_BUILD=1.10.0-git5490
ARG AMXX_BASE_SHA256=ca8aae6fa1c5fdd9951eb4aaececb4d3f48a72543a15d223176e6a0187079de0
ARG AMXX_CSTRIKE_SHA256=22741b6ab71c059d9d674cce49c64a72f588fcd76c3db52e05b133ec28f1414c
ARG REUNION_VERSION=0.2.0.25
ARG REUNION_SHA256=0f238276719274216bd169c578eac2db4e041946b8b9f0e407e41ef9d85efdf5
ARG AQS_COMMIT=6e9d36a01469150c94bd68ccebe6d5ca6f0b9292
ARG AQS_SHA256=177a0579fa3909e847c3af2adab64b23231362a3ec8372ca9f6e05c48b78f6e3
COPY rehlds-release-key.asc /tmp/
WORKDIR /dl
RUN set -eu; gh=https://github.com/rehlds; amxx="https://www.amxmodx.org/amxxdrop/${AMXX_BUILD%.*-*}" \
 && get() { curl -fsSL --proto '=https' -o "$1" "$2"; } \
 && get rehlds.zip       "$gh/ReHLDS/releases/download/$REHLDS_VERSION/rehlds-bin-$REHLDS_VERSION.zip" \
 && get rehlds.zip.asc   "$gh/ReHLDS/releases/download/$REHLDS_VERSION/rehlds-bin-$REHLDS_VERSION.zip.asc" \
 && get regamedll.zip    "$gh/ReGameDLL_CS/releases/download/$REGAMEDLL_VERSION/regamedll-bin-$REGAMEDLL_VERSION.zip" \
 && get regamedll.zip.asc "$gh/ReGameDLL_CS/releases/download/$REGAMEDLL_VERSION/regamedll-bin-$REGAMEDLL_VERSION.zip.asc" \
 && get metamod.zip      "$gh/Metamod-R/releases/download/$METAMOD_VERSION/metamod-bin-$METAMOD_VERSION.zip" \
 && get reunion.zip      "$gh/ReUnion/releases/download/$REUNION_VERSION/reunion-$REUNION_VERSION.zip" \
 && get amxx-base.tgz    "$amxx/amxmodx-$AMXX_BUILD-base-linux.tar.gz" \
 && get amxx-cstrike.tgz "$amxx/amxmodx-$AMXX_BUILD-cstrike-linux.tar.gz" \
 && get AQS.sma          "https://raw.githubusercontent.com/ClaudiuHKS/AdvancedQuakeSounds/$AQS_COMMIT/AQS.sma" \
 && printf '%s  %s\n' \
      "$REHLDS_SHA256" rehlds.zip  "$REGAMEDLL_SHA256" regamedll.zip  "$METAMOD_SHA256" metamod.zip \
      "$REUNION_SHA256" reunion.zip  "$AMXX_BASE_SHA256" amxx-base.tgz  "$AMXX_CSTRIKE_SHA256" amxx-cstrike.tgz \
      "$AQS_SHA256" AQS.sma \
    | sha256sum -c - \
 && gpg --dearmor </tmp/rehlds-release-key.asc >/tmp/rehlds.gpg \
 && gpgv --keyring /tmp/rehlds.gpg rehlds.zip.asc rehlds.zip \
 && gpgv --keyring /tmp/rehlds.gpg regamedll.zip.asc regamedll.zip \
 && for z in rehlds regamedll metamod reunion; do mkdir "$z" && unzip -q "$z.zip" -d "$z"; done \
 && out=/out && mkdir -p $out/cstrike/addons/metamod $out/cstrike/addons/reunion \
 && cp -a rehlds/bin/linux32/. $out/ \
 && cp -a regamedll/bin/linux32/cstrike/. $out/cstrike/ \
 && cp metamod/addons/metamod/metamod_i386.so metamod/addons/metamod/config.ini $out/cstrike/addons/metamod/ \
 && cp reunion/bin/Linux/reunion_mm_i386.so $out/cstrike/addons/reunion/ \
 && tar -xzf amxx-base.tgz -C $out/cstrike && tar -xzf amxx-cstrike.tgz -C $out/cstrike \
 && cp AQS.sma $out/cstrike/addons/amxmodx/scripting/ \
 && chmod 0755 $out/hlds_linux $out/hltv

# Stage 2: the base minus what we replace. Its custom content comes from the fun assets bucket, mounted as
# cstrike_downloads (content.yml). The base added its custom maps/sounds/sprites/overviews/skies as root,
# while stock Steam files are owned by steam: remove the root-owned ones, then fail the build unless the
# maps left are exactly stock-maps.txt (which deploy.sh trusts as "shipped by the image"). Its legacy
# Metamod, AMX Mod X 1.8.2 and dproto go too; stage 1's files are laid over what is left, and liblist.gam
# loads Metamod-R. PODBot writes its visibility table and experience data next to its waypoints.
FROM cajuclc/cstrike-docker@sha256:fa84f3a3ae26b58d6c31e5a902eb717f6e24b70c87be379a2ece597458eb1bd8 AS stripped
USER root
COPY stock-maps.txt /tmp/stock-maps.txt
RUN cd /home/steam/cstrike/cstrike \
 && find maps sound sprites overviews gfx models -type f -user root -delete \
 && ls maps | sed -n 's/\.bsp$//p' | sort | diff - /tmp/stock-maps.txt \
 && rm /tmp/stock-maps.txt \
 && rm -r addons/dproto dproto.cfg addons/metamod addons/amxmodx \
 && sed -i 's|^gamedll_linux .*|gamedll_linux "addons/metamod/metamod_i386.so"|' liblist.gam \
 && grep -qx 'gamedll_linux "addons/metamod/metamod_i386.so"' liblist.gam \
 && chown -R steam:steam addons/podbot
COPY --from=releases --chown=steam:steam /out/ /home/steam/cstrike/
# amxxpc is a 32-bit glibc binary: it runs here (the base has the 32-bit libs HLDS needs), not in alpine.
RUN cd /home/steam/cstrike/cstrike/addons/amxmodx/scripting \
 && ./amxxpc AQS.sma -o../plugins/AQS.amxx \
 && chown steam:steam ../plugins/AQS.amxx

# Stage 3: stage 2's filesystem as one layer, so the deleted files are really gone (deleting them in a
# layer on top of the base would only hide them). COPY drops the base's image config: re-declare it
# exactly as the base has it (docker inspect: User, Env, WorkingDir, Volumes, Entrypoint; no Cmd).
FROM scratch
COPY --from=stripped / /
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    USER=steam \
    HOMEDIR=/home/steam \
    STEAMCMDDIR=/home/steam/steamcmd \
    CSTRIKE=/home/steam/cstrike \
    PORT=27015 \
    MAP=de_dust2 \
    MAXPLAYERS=16 \
    SV_LAN=0
VOLUME /home/steam/steamcmd
WORKDIR /home/steam/cstrike
USER steam
ENTRYPOINT ["/bin/sh", "-c", "./hlds_run -game cstrike -strictportbind -ip 0.0.0.0 -port $PORT +sv_lan $SV_LAN +map $MAP -maxplayers $MAXPLAYERS"]

# Non-secret config baked in: addons/ holds the Metamod and AMX Mod X configs we rely on (the base's, minus
# dproto, plus Reunion first in Metamod's plugins.ini). server.cfg and users.ini hold secrets: deploy.sh
# renders them and compose.yml mounts them read-only.
COPY --chown=steam:steam addons/ /home/steam/cstrike/cstrike/addons/
COPY --chown=steam:steam mapcycle.txt /home/steam/cstrike/cstrike/mapcycle.txt
COPY --chown=steam:steam maps.ini /home/steam/cstrike/cstrike/addons/amxmodx/configs/maps.ini
