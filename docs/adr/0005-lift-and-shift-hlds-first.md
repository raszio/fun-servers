# Lift-and-shift the current HLDS stack before upgrading it

The cs16 App moves into this repo as it runs today (the same HLDS image, `server.cfg` and maps), and only then gets upgraded (ReHLDS, ReGameDLL, AMX Mod X 1.10). Changing how it is deployed and what is deployed at the same time would make any breakage hard to attribute.

## Consequences

- The legacy root files (`deploy.sh`, `setup.sh`, `docker-compose.yml`, `.env.example`, `server.cfg`) stay in place until cutover, and `scripts/check-repo.sh` tolerates `.env.example` until then.
- The upgrade is a separate, later change with its own evaluation.
