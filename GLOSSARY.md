# Fun Servers

Infrastructure-as-code for the Operator's own game and hobby servers: the "fun" sibling of client-servers. Same vocabulary, lighter threat model: no Clients, no business data, downtime is acceptable.

## Language

### Who

**Operator**:
A person who administers Servers through this repo (has SSH and secret-decryption access).
_Avoid_: Admin, owner

### Where

**Server**:
One host, declared by one folder in this repo (`servers/<server>/`).
_Avoid_: Host, VPS, node, box, instance

**Platform**:
The services every Server runs regardless of which Apps it hosts (container runtime, backup tooling).
_Avoid_: Core, infra, base stack

### What

**App**:
An application deployed on a Server (e.g. the cs16 game server), together with everything it exclusively owns: config, content, state.
_Avoid_: Service, stack, application container
