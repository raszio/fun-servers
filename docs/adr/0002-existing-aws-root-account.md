# Fun Servers stay in the existing AWS root account

fun-gru1 already runs in the Operator's existing AWS root account, and it stays there for now. Fun Servers hold no Client data, so mixing them with that account's other resources risks only the Operator's own things. Moving to a dedicated account (an AWS Organizations member, like client-servers' split in its ADR 0005) is a later option, cheap to do once the buckets and the Server are declared here.

## Consequences

- IAM for fun resources (the Server's role, bucket policies) must be scoped tightly by name, since the account is shared with unrelated resources.
- Billing for fun Servers is mixed with the account's other costs; tag fun resources so they can be told apart.
- The account ID never appears in this public repo: commands take it from the Operator's AWS CLI profile.
