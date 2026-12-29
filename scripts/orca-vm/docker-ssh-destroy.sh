#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

payload="$(cat)"
resource_id="$(lifecycle_resource_id "$payload")"
if [ -z "$resource_id" ]; then
  echo "No resource id in lifecycle payload and no matching container found" >&2
  exit 1
fi

ssh_host="$(resolve_value SSH_HOST host '127.0.0.1')"
known_hosts="$HOME/.ssh/known_hosts"
port="$(docker port "$resource_id" 22/tcp 2>/dev/null | head -n 1 | sed -E 's/.*:([0-9]+)$/\1/' || true)"
host_key=""
if [ -n "$port" ]; then
  host_key="$(docker exec "$resource_id" cat /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || true)"
fi

docker rm -f "$resource_id" >/dev/null 2>&1 || true

if [ -n "$port" ] && [ -n "$host_key" ] && [ -f "$known_hosts" ]; then
  if grep -qxF "[$ssh_host]:$port $host_key" "$known_hosts"; then
    ssh-keygen -R "[$ssh_host]:$port" -f "$known_hosts" >/dev/null 2>&1 || true
  fi
fi
