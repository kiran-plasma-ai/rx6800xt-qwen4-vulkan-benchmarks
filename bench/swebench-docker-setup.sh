#!/usr/bin/env bash
# Prepare the host for a local-model SWE-bench run through Harbour.
#
# Usage: swebench-docker-setup.sh [port] [docker-gateway]
#   port             model server port          default: 8882
#   docker-gateway   default bridge address    default: discover docker0
#
# The model server must listen on 0.0.0.0 or on the bridge gateway. A server
# bound only to 127.0.0.1 is unreachable from a container. No socat relay is
# needed. This script starts Docker, adds the UFW rule that lets the task
# network reach the bridge, and verifies both loopback and bridge health.
set -euo pipefail

PORT=${1:-8882}
GATEWAY=${2:-}

say() {
    printf '%s\n' "$*"
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
    die "invalid port: $PORT"
fi

# --- Docker -----------------------------------------------------------------
if ! systemctl is-active --quiet docker; then
    say "docker is not active; starting it (sudo)"
    sudo systemctl start docker
fi

for _ in $(seq 1 30); do
    systemctl is-active --quiet docker && break
    sleep 1
done
systemctl is-active --quiet docker || die "docker did not start"
say "docker: active"

if ! command -v docker >/dev/null; then
    die "docker CLI not found"
fi

if [ -z "$GATEWAY" ]; then
    GATEWAY=$(docker network inspect bridge \
        --format '{{range .IPAM.Config}}{{.Gateway}}{{end}}' 2>/dev/null | head -n1 || true)
fi
[ -n "$GATEWAY" ] || GATEWAY=172.17.0.1
say "docker bridge gateway: $GATEWAY"

# --- UFW --------------------------------------------------------------------
if command -v ufw >/dev/null; then
    UFW_STATUS=$(sudo ufw status 2>/dev/null | head -n1 || true)
    if [[ "$UFW_STATUS" == *"Status: active"* ]]; then
        RULE_PRESENT=$(sudo ufw status 2>/dev/null | grep -F "$GATEWAY $PORT/tcp" || true)
        if [ -z "$RULE_PRESENT" ]; then
            say "adding UFW rule for $GATEWAY:$PORT"
            sudo ufw allow from 172.16.0.0/12 to "$GATEWAY" port "$PORT" proto tcp \
                comment 'swe-bench agents to local model'
        else
            say "UFW rule already present"
        fi
    else
        say "UFW is not active; no rule added"
    fi
else
    say "ufw not installed; no rule added"
fi

# --- Listener and health ----------------------------------------------------
LISTEN=$(ss -ltn "( sport = :$PORT )" 2>/dev/null | tail -n +2 || true)
if [ -z "$LISTEN" ]; then
    die "nothing is listening on port $PORT"
fi
say "listeners on :$PORT"
printf '%s\n' "$LISTEN"

if ! printf '%s\n' "$LISTEN" | grep -Eq "0\\.0\\.0\\.0:$PORT|\\*:$PORT|\\[::\\]:$PORT|$GATEWAY:$PORT"; then
    die "port $PORT is bound only to a container-unreachable address; set --host 0.0.0.0 or --host $GATEWAY"
fi

if ! curl -sf "http://127.0.0.1:$PORT/health" >/dev/null; then
    die "loopback health check failed on 127.0.0.1:$PORT"
fi
if ! curl -sf "http://$GATEWAY:$PORT/health" >/dev/null; then
    die "bridge health check failed on $GATEWAY:$PORT"
fi

say "health: loopback and bridge both ok"
say
say "Harbor environment:"
say "  OPENAI_API_BASE=http://$GATEWAY:$PORT/v1"
say "  OPENAI_API_KEY=dummy"
say "  --allow-agent-host $GATEWAY"
say
say "A model service listening on 0.0.0.0 is still protected by the UFW rule above;"
say "do not expose the port without a firewall or an API key."
