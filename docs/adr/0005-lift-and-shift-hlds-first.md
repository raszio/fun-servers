# Lift-and-shift the current HLDS stack before upgrading it

The cs16 App moves into this repo as it runs today (the same HLDS image, `server.cfg` and maps), and only then gets upgraded (ReHLDS, ReGameDLL, AMX Mod X 1.10). Changing how it is deployed and what is deployed at the same time would make any breakage hard to attribute.

## Consequences

- The legacy root files (`deploy.sh`, `setup.sh`, `docker-compose.yml`, `.env.example`, `server.cfg`) stayed in place until the cutover (issue #7, done 2026-12-02), then were removed along with their exceptions.
- The upgrade is a separate, later change with its own evaluation: ADR 0006.
