# No fixed IP: the Server is started on demand and DNS follows it

fun-gru1 is stopped most of the time and runs only when someone wants to play. An existing n8n form (outside this repo) starts the instance and updates the Cloudflare record `fun-gru1.davi.dev.br` to its new public IP. We don't attach an Elastic IP: AWS bills for public IPv4 addresses, including an Elastic IP while its instance is stopped, and DNS already solves "where is it now".

## Consequences

- Players and the Operator always use the DNS name, never an IP. `server.yml` and Ansible inventory refer to `fun-gru1.davi.dev.br`.
- After a start, connect only once DNS has updated (short TTL on the record).
- SSH host keys stay the same across stop/start, but the IP changes: `known_hosts` entries should be keyed by name.
- The n8n form and its AWS/Cloudflare credentials are managed outside this repo.
