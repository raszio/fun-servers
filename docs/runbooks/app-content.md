# App content (maps, sounds, sprites)

An App's custom content isn't in its image: it lives in the public fun assets bucket (`assets_bucket` in `servers/<server>/server.yml`, [ADR 0004](../adr/0004-public-assets-and-private-backups-buckets.md)) under the prefix in the App's `content.yml`. Deploy mirrors it bucket → laptop cache (`~/.cache/fun-servers/assets/`) → `<app dir>/content/` on the Server; the Server has no AWS credentials. cs16 mounts it read-only as `cstrike_downloads`, which HLDS searches after `cstrike/`. Keys mirror the game dir: `s3://fun-app-assets-sa-east-1/cs16/maps/de_x.bsp`.

## Add a map (cs16)

1. Upload the map and its companions (`.bsp`, plus any `.txt`/`.res`/`.wad`, sounds, sprites, overview), keeping game-dir paths:
   `aws s3 cp de_x.bsp s3://fun-app-assets-sa-east-1/cs16/maps/de_x.bsp`
   (a folder laid out like `cstrike/`: `aws s3 sync ./cstrike/ s3://fun-app-assets-sa-east-1/cs16/`).
2. Add it to `servers/fun-gru1/apps/cs16/mapcycle.txt` and/or `maps.ini`, commit.
3. `make deploy HOST=fun-gru1 APP=cs16`. No image rebuild. The deploy refuses, before touching the Server, if a map in `mapcycle.txt` or `maps.ini` is neither in the bucket nor in `stock-maps.txt`.
4. Check: `rcon changelevel de_x`. Players download it from fastdl ([runbook](fastdl.md)): nothing to do there.

Remove a map: delete it from the lists first, deploy, then `aws s3 rm` it (versioned: recoverable for 30 days). The next deploy removes it from the Server.

## Create or re-harden the bucket

`AWS_PROFILE=<fun account profile> scripts/aws-assets-bucket-setup.sh fun-gru1`. Safe to re-run: it creates the bucket if missing, then re-applies public object reads (no listing, no writes), ACLs off, SSE, versioning with 30-day noncurrent expiry.

## Seed (one-off, done 2026-12 for issue #4)

The bucket was seeded with the 786 custom files of the legacy server (host overlay + the base image's own custom files such as `35hp_2.bsp`), copied from a throwaway container of the legacy image so `cs16_dedicated` wasn't touched:

```
ssh raszio@<server> 'docker run --rm -i --log-driver none --network none --entrypoint tar <legacy image id> \
  -C /home/steam/cstrike/cstrike --verbatim-files-from -cf - -T -' <custom-files.txt | tar -x -C seed/cs16
aws s3 sync seed/cs16/ s3://fun-app-assets-sa-east-1/cs16/
```

Streaming files out of a container: always `--log-driver none` (otherwise Docker also writes the whole stream to the container's JSON log and fills the disk), and let `--rm` remove it (a `docker rm -f` leaves the image's anonymous `steamcmd` volume behind).
