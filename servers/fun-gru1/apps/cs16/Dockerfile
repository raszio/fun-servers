# App cs16 image: the legacy base image (HLDS + Metamod + AMX Mod X 1.8.2 + dproto + PODBot), pinned by
# digest so a rebuild runs exactly what was tested. Bump the digest on purpose, never use a tag.
FROM cajuclc/cstrike-docker@sha256:fa84f3a3ae26b58d6c31e5a902eb717f6e24b70c87be379a2ece597458eb1bd8

# No custom content in the image: it comes from the fun assets bucket, mounted as cstrike_downloads
# (content.yml). The base image added its custom maps/sounds/sprites/overviews/skies as root, while
# stock Steam files are owned by steam: remove the root-owned ones, then fail the build unless the
# maps left are exactly stock-maps.txt (which deploy.sh trusts as "shipped by the image").
# The files stay in the pinned base layers (~42 MB); they are just no longer visible to HLDS.
USER root
COPY stock-maps.txt /tmp/stock-maps.txt
RUN cd /home/steam/cstrike/cstrike \
 && find maps sound sprites overviews gfx models -type f -user root -delete \
 && ls maps | sed -n 's/\.bsp$//p' | sort | diff - /tmp/stock-maps.txt \
 && rm /tmp/stock-maps.txt
USER steam

# Non-secret config baked in. server.cfg and users.ini hold secrets: deploy.sh renders them and
# compose.yml mounts them read-only.
COPY --chown=steam:steam mapcycle.txt /home/steam/cstrike/cstrike/mapcycle.txt
COPY --chown=steam:steam maps.ini /home/steam/cstrike/cstrike/addons/amxmodx/configs/maps.ini
