# App cs16 image: the legacy base image (HLDS + Metamod + AMX Mod X 1.8.2 + dproto + PODBot), pinned by
# digest so a rebuild runs exactly what was tested. Bump the digest on purpose, never use a tag.
FROM cajuclc/cstrike-docker@sha256:fa84f3a3ae26b58d6c31e5a902eb717f6e24b70c87be379a2ece597458eb1bd8

# Non-secret config baked in. server.cfg and users.ini hold secrets: deploy.sh renders them and
# compose.yml mounts them read-only.
COPY --chown=steam:steam mapcycle.txt /home/steam/cstrike/cstrike/mapcycle.txt
COPY --chown=steam:steam maps.ini /home/steam/cstrike/cstrike/addons/amxmodx/configs/maps.ini
