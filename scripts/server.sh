#!/usr/bin/env bash
# scripts/server.sh status|stop [--ssh-name <dns name>] [--yes] <server>
#   status -> EC2 instance state + public IP, whether DNS points at it, and the containers running there.
#             Works without AWS credentials (skips the instance part, says so).
#   stop   -> stops the EC2 instance (found by its Name tag, never a hard-coded ID). Asks first unless --yes.
#             The DNS record is left as is; the n8n start form rewrites it on the next start.
# Starting a Server is the n8n form's job (docs/adr/0003), not this script's.
source "$(dirname "$0")/lib.sh"
need aws dig ssh

usage="usage: scripts/server.sh status|stop [--ssh-name <dns name>] [--yes] <server>"
[[ $# -ge 1 ]] || die "$usage"
cmd=$1; shift
host='' yes=0 server=''
while [[ $# -gt 0 ]]; do
  case $1 in
    --ssh-name) [[ -n ${2:-} ]] || die "$1 needs a value. $usage"; host=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -*) die "unknown option $1. $usage" ;;
    *) [[ -z $server ]] || die "$usage"; server=$1; shift ;;
  esac
done
[[ -n $server ]] || die "$usage"
host=${host:-$(server_cfg "$server" dns)}

case $cmd in
  status)
    id='' state='' ip=''
    if info=$(instance "$server" 2>&1); then
      read -r id state ip <<<"$info"
      echo "instance: $id $state ${ip/None/(no public IP)}"
    else
      echo "AWS: unavailable (${info#✗ }); instance state unknown"
    fi
    dns=$(resolve "$host" | paste -sd, -)
    if [[ -z $ip || $ip == None ]]; then
      echo "DNS: $host -> ${dns:-(nothing)}"
    elif grep -qxF "$ip" <<<"${dns//,/$'\n'}"; then
      echo "DNS ok: $host -> $dns"
    else
      echo "DNS stale: $host -> ${dns:-(nothing)}, instance is at $ip"
    fi
    if [[ -n $state && $state != running ]]; then
      echo "$server is $state. $N8N_HINT"
      exit 0
    fi
    echo "containers on $host:"
    ssh -n -o ConnectTimeout=10 "$(operator_user)@$host" \
      "docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'" \
      || echo "(SSH to $host failed)"
    ;;
  stop)
    info=$(instance "$server")
    read -r id state ip <<<"$info"
    if [[ $state == stopped || $state == stopping ]]; then
      echo "$server ($id) is already $state"; exit 0
    fi
    if ((!yes)); then
      [[ -t 0 ]] || die "refusing to stop $server without confirmation: pass --yes"
      read -r -p "Stop $server ($id, $state at ${ip}): players will be dropped. Type the Server name to confirm: " answer
      [[ $answer == "$server" ]] || die "not confirmed"
    fi
    aws ec2 stop-instances --region "$(server_cfg "$server" region)" --instance-ids "$id" >/dev/null
    log "stopping $server ($id). Start it again with the n8n form."
    ;;
  *) die "unknown command $cmd (status|stop; start is the n8n form)" ;;
esac
