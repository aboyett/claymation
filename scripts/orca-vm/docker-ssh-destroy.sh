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
meta_host="$(metadata_read "$resource_id" host)"
meta_port="$(metadata_read "$resource_id" port)"
meta_key="$(metadata_read "$resource_id" hostKey)"
[ -n "$meta_host" ] || meta_host="$ssh_host"

if ! docker inspect "$resource_id" >/dev/null 2>&1; then
  if [ -n "$meta_port" ] && [ -n "$meta_key" ]; then
    remove_known_host_if_matches "$meta_host" "$meta_port" "$meta_key"
  fi
  remove_metadata "$resource_id"
  exit 0
fi

port="$meta_port"
if [ -z "$port" ]; then
  port="$(published_port "$resource_id")"
fi
host_key="$meta_key"
if [ -z "$host_key" ] && [ -n "$port" ]; then
  host_key="$(read_host_key "$resource_id")"
fi

if ! docker rm -f "$resource_id" >/dev/null; then
  echo "Failed to remove container ${resource_id}" >&2
  exit 1
fi

if [ -n "$port" ] && [ -n "$host_key" ]; then
  remove_known_host_if_matches "$meta_host" "$port" "$host_key"
fi
remove_metadata "$resource_id"
