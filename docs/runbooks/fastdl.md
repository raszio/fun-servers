# Fastdl (cs16 map downloads over HTTP)

A player missing a custom map downloads it from `sv_downloadurl` (`http://cs16fastdl.davi.dev.br/cstrike/` in `servers/fun-gru1/apps/cs16/server.cfg.template`, unchanged). That host is a CloudFront distribution over the fun assets bucket ([ADR 0004](../adr/0004-public-assets-and-private-backups-buckets.md)), origin path `/cs16`; a CloudFront Function strips `/cstrike/`, so `/cstrike/maps/de_x.bsp` serves `s3://fun-app-assets-sa-east-1/cs16/maps/de_x.bsp`. Plain HTTP, never redirected: the HL client only speaks HTTP. New maps need nothing here: upload them ([App content](app-content.md)).

`scripts/aws-fastdl-setup.sh fun-gru1 cs16` creates or re-applies everything (ACM certificate in us-east-1, Function, distribution) and prints the record values. Never commit those values: this repo is public. Cloudflare records are added by hand, all **DNS only (grey cloud)**, zone `davi.dev.br`.

## Set up

1. `AWS_PROFILE=<fun account profile> scripts/aws-fastdl-setup.sh fun-gru1 cs16`. First run: certificate `PENDING_VALIDATION`, distribution without alias.
2. Check the distribution (a few minutes after creation): `curl -sI http://<distribution domain>/cstrike/maps/<custom map>.bsp` → `200`, no `Location:` header.
3. Cloudflare: add record 1, `CNAME <validation name> → <validation value>`, both as printed by the script. Keep it forever: ACM renewals use it.
4. Wait for the certificate: `aws acm list-certificates --region us-east-1 --query "CertificateSummaryList[?DomainName=='cs16fastdl.davi.dev.br'].Status"` → `ISSUED`.
5. Re-run step 1. It attaches the certificate and adds `cs16fastdl.davi.dev.br` as alias, unless another distribution of the account still holds it (the old fastdl): then it prints a TXT record.
6. Only if step 5 printed it: Cloudflare, add `TXT _cs16fastdl → <distribution domain>` (as printed), then `scripts/aws-fastdl-setup.sh --move-alias fun-gru1 cs16`. This moves the alias off the old distribution (CloudFront AssociateAlias): from then on `cs16fastdl.davi.dev.br` is served by the new one, whatever the CNAME says. Delete the TXT record afterwards.
7. Cloudflare: set record 2, `CNAME cs16fastdl → <distribution domain>` (as printed).
8. Check: `curl -sI http://cs16fastdl.davi.dev.br/cstrike/maps/<custom map>.bsp` → `200`, no `Location:`. In game: delete that map from the client's `cstrike_downloads/maps/`, join the Server, it downloads.

Rollback before step 6: point record 2 back at the old value. After step 6: run `aws cloudfront associate-alias` the other way (needs the TXT record pointing at the old distribution).
