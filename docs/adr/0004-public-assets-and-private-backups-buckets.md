# Two fun buckets: public assets and private, versioned backups

Fun content gets its own two S3 buckets, separate from client-servers' business buckets:

- **fun assets bucket** (public read): content players download, e.g. cs16 maps for fastdl. Nothing in it is secret, and it can be rebuilt from the original sources.
- **fun backups bucket** (private, versioned): App state that can't be rebuilt, e.g. bans and stats. Versioning with a noncurrent-version expiry makes an overwrite or delete recoverable.

Business buckets are not used for fun content: a public game asset must never share a bucket, policy or CDN with Client data.

## Consequences

- Two bucket policies with opposite postures; keep each bucket single-purpose so a policy change can't expose the other's content.
- Both bucket names are committed, and scripts read them from the repo: `assets_bucket` in `servers/<server>/server.yml` (`fun-app-assets-sa-east-1`) and `backups_bucket` in `ansible/group_vars/all.yml` (`fun-backups-sa-east-1`). That is safe because the names reveal nothing: no account ID, no Operator name. A bucket name that would reveal account details must not be committed. Such a bucket would get a neutral name instead.
- Each Server reaches the backups bucket only through its instance role, limited to its own `<server>/` prefix and without delete (`scripts/aws-server-role-setup.sh`).
