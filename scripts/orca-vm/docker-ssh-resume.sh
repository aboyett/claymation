#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

payload="$(cat)"
resource_id="$(lifecycle_resource_id "$payload")"
if [ -z "$resource_id" ]; then
  echo "No resource id in lifecycle payload" >&2
  exit 1
fi

docker start "$resource_id" >/dev/null

port="$(docker port "$resource_id" 22/tcp 2>/dev/null | head -n 1 | sed -E 's/.*:([0-9]+)$/\1/' || true)"
if [ -z "$port" ]; then
  echo "Container has no published SSH port" >&2
  exit 1
fi

project_root="$(resolve_value PROJECT_ROOT projectRoot '/home/orca/claymation')"
ssh_user="$(resolve_value SSH_USER sshUser 'orca')"
ssh_host="$(resolve_value SSH_HOST host '127.0.0.1')"
ensure_ssh_key

ssh_opts=(-i "$ORCA_VM_KEY_FILE" -p "$port" -o BatchMode=yes -o StrictHostKeyChecking=yes \
  -o IdentitiesOnly=yes -o UserKnownHostsFile="$HOME/.ssh/known_hosts" -o ConnectTimeout=5)
for _ in $(seq 1 30); do
  if ssh "${ssh_opts[@]}" "${ssh_user}@${ssh_host}" 'true' >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done

emit_connection_result "$resource_id" "$port" "$project_root" "$ssh_user" "$ssh_host" "$ORCA_VM_KEY_FILE"
