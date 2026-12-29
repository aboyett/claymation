#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

payload="$(cat)"
resource_id="$(lifecycle_resource_id "$payload")"
if [ -z "$resource_id" ]; then
  echo "No resource id in lifecycle payload" >&2
  exit 1
fi

project_root="$(resolve_value PROJECT_ROOT projectRoot '/home/orca/claymation')"
ssh_user="$(resolve_value SSH_USER sshUser 'orca')"
ssh_host="$(resolve_value SSH_HOST host '127.0.0.1')"
ensure_ssh_key

old_port="$(metadata_read "$resource_id" port)"
old_host="$(metadata_read "$resource_id" host)"
old_key="$(metadata_read "$resource_id" hostKey)"
[ -n "$old_host" ] || old_host="$ssh_host"

port=""
started=0
new_entry_written=0
cleanup_on_error() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$new_entry_written" = 1 ]; then
      remove_known_host "$ssh_host" "$port"
    fi
    if [ "$started" = 1 ]; then
      docker stop "$resource_id" >/dev/null 2>&1 || true
    fi
    if [ -n "$old_port" ] && [ -n "$old_key" ]; then
      write_metadata "$resource_id" "$old_host" "$old_port" "$old_key"
    else
      remove_metadata "$resource_id"
    fi
  fi
}
trap cleanup_on_error EXIT

docker start "$resource_id" >/dev/null
started=1

port="$(published_port "$resource_id")"
if [ -z "$port" ]; then
  echo "Container has no published SSH port" >&2
  exit 1
fi

if ! upsert_known_host "$resource_id" "$ssh_host" "$port"; then
  echo "Container has no readable SSH host key" >&2
  exit 1
fi
new_entry_written=1

if ! wait_for_ssh "$port" "$ssh_user" "$ssh_host"; then
  echo "SSH did not become ready on ${ssh_host}:${port}" >&2
  docker logs "$resource_id" >&2 || true
  exit 1
fi

if [ -n "$old_port" ] && [ "$old_port" != "$port" ]; then
  remove_known_host_if_matches "$old_host" "$old_port" "$old_key"
fi

emit_connection_result "$resource_id" "$port" "$project_root" "$ssh_user" "$ssh_host" "$ORCA_VM_KEY_FILE"
