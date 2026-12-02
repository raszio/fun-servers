# App cs16 image: the legacy base image (HLDS + Metamod + AMX Mod X 1.8.2 + dproto + PODBot), pinned by
# digest so a rebuild runs exactly what was tested. Bump the digest on purpose, never use a tag.

# Stage 1: the base minus its custom content. That content comes from the fun assets bucket, mounted as
# cstrike_downloads (content.yml). The base added its custom maps/sounds/sprites/overviews/skies as root,
# while stock Steam files are owned by steam: remove the root-owned ones, then fail the build unless the
# maps left are exactly stock-maps.txt (which deploy.sh trusts as "shipped by the image").
FROM cajuclc/cstrike-docker@sha256:fa84f3a3ae26b58d6c31e5a902eb717f6e24b70c87be379a2ece597458eb1bd8 AS stripped
USER root
COPY stock-maps.txt /tmp/stock-maps.txt
RUN cd /home/steam/cstrike/cstrike \
 && find maps sound sprites overviews gfx models -type f -user root -delete \
 && ls maps | sed -n 's/\.bsp$//p' | sort | diff - /tmp/stock-maps.txt \
 && rm /tmp/stock-maps.txt

# Stage 2: stage 1's filesystem as one layer, so the deleted files are really gone (deleting them in a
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

# Non-secret config baked in. server.cfg and users.ini hold secrets: deploy.sh renders them and
# compose.yml mounts them read-only.
COPY --chown=steam:steam mapcycle.txt /home/steam/cstrike/cstrike/mapcycle.txt
COPY --chown=steam:steam maps.ini /home/steam/cstrike/cstrike/addons/amxmodx/configs/maps.ini
