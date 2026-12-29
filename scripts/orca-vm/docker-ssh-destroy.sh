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

if ! docker inspect "$resource_id" >/dev/null 2>&1; then
  remove_metadata "$resource_id"
  exit 0
fi

port="$(metadata_read "$resource_id" port)"
host_key="$(metadata_read "$resource_id" hostKey)"
if [ -z "$port" ]; then
  port="$(published_port "$resource_id")"
fi
if [ -z "$host_key" ] && [ -n "$port" ]; then
  host_key="$(read_host_key "$resource_id")"
fi

if ! docker rm -f "$resource_id" >/dev/null; then
  echo "Failed to remove container ${resource_id}" >&2
  exit 1
fi
remove_metadata "$resource_id"

if [ -n "$port" ] && [ -n "$host_key" ] && [ -f "$known_hosts" ]; then
  if grep -qxF "[$ssh_host]:$port $host_key" "$known_hosts"; then
    remove_known_host "$ssh_host" "$port"
  fi
fi
