#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

log() { printf '%s\n' "$*" >&2; }

instance_id="${ORCA_VM_INSTANCE_ID:-$(node -e 'process.stdout.write(require("crypto").randomUUID())')}"
recipe_id="${ORCA_RECIPE_ID:-docker-ssh}"
name="$(container_name_for "orca-${recipe_id}-${instance_id}")"

snapshot_id="$(resolve_value DOCKER_SSH_IMAGE snapshotId '')"
if [ -z "$snapshot_id" ]; then
  log "No authenticated snapshot id in state. Run docker-ssh-base-snapshot.sh and docker-ssh-base-auth.sh first."
  exit 1
fi
if ! docker image inspect "$snapshot_id" >/dev/null 2>&1; then
  log "Authenticated image not found: ${snapshot_id}"
  exit 1
fi

repo_url="$(resolve_value ORCA_REPO_URL repoUrl 'https://github.com/fournarin/claymation.git')"
push_remote_url="$(resolve_value PUSH_REMOTE_URL pushRemoteUrl 'https://github.com/fournarin/claymation.git')"
repo_ref="$(resolve_value ORCA_REPO_REF repoRef 'main')"
project_root="$(resolve_value PROJECT_ROOT projectRoot '/home/orca/claymation')"
ssh_user="$(resolve_value SSH_USER sshUser 'orca')"
ssh_host="$(resolve_value SSH_HOST host '127.0.0.1')"

ensure_ssh_key
pubkey="$(cat "$ORCA_VM_KEY_FILE.pub")"

cleanup_on_error() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    docker rm -f "$name" >/dev/null 2>&1 || true
  fi
}
trap cleanup_on_error EXIT

docker rm -f "$name" >/dev/null 2>&1 || true
log "Starting container ${name} from ${snapshot_id}..."
docker run -d --name "$name" -p 127.0.0.1::22 \
  -e "ORCA_SSH_PUBLIC_KEY=$pubkey" "$snapshot_id" >/dev/null

port=""
for _ in $(seq 1 50); do
  port="$(docker port "$name" 22/tcp 2>/dev/null | head -n 1 | sed -E 's/.*:([0-9]+)$/\1/' || true)"
  if [ -n "$port" ]; then
    break
  fi
  sleep 0.2
done
if [ -z "$port" ]; then
  log "Failed to read the container's published SSH port."
  docker logs "$name" >&2 || true
  exit 1
fi

host_key=""
for _ in $(seq 1 100); do
  host_key="$(docker exec "$name" sh -c 'cat /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null' || true)"
  if [ -n "$host_key" ]; then
    break
  fi
  sleep 0.2
done
if [ -z "$host_key" ]; then
  log "Container did not generate an SSH host key."
  docker logs "$name" >&2 || true
  exit 1
fi

known_hosts="$HOME/.ssh/known_hosts"
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
touch "$known_hosts"
chmod 600 "$known_hosts"
ssh-keygen -R "[$ssh_host]:$port" -f "$known_hosts" >/dev/null 2>&1 || true
printf '[%s]:%s %s\n' "$ssh_host" "$port" "$host_key" >> "$known_hosts"

ssh_opts=(-i "$ORCA_VM_KEY_FILE" -p "$port" -o BatchMode=yes -o StrictHostKeyChecking=yes \
  -o IdentitiesOnly=yes -o UserKnownHostsFile="$known_hosts" -o ConnectTimeout=5)

ready=0
for _ in $(seq 1 60); do
  if ssh "${ssh_opts[@]}" "${ssh_user}@${ssh_host}" 'true' >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 0.5
done
if [ "$ready" != 1 ]; then
  log "SSH did not become ready on ${ssh_host}:${port}."
  docker logs "$name" >&2 || true
  ssh "${ssh_opts[@]}" "${ssh_user}@${ssh_host}" 'true' >&2 || true
  exit 1
fi

log "Syncing ${repo_url} (${repo_ref}) to ${project_root}..."
remote_sync='set -euo pipefail
export GIT_TERMINAL_PROMPT=0
[ -d "$project_root/.git" ] || git clone "$repo_url" "$project_root"
cd "$project_root"
git remote set-url origin "$repo_url"
if [ -n "$push_remote_url" ]; then
  if git remote get-url fork >/dev/null 2>&1; then
    git remote set-url fork "$push_remote_url"
  else
    git remote add fork "$push_remote_url"
  fi
  git config remote.pushDefault fork
fi
git fetch origin "$repo_ref"
git checkout -B "$repo_ref" FETCH_HEAD'
ssh "${ssh_opts[@]}" "${ssh_user}@${ssh_host}" \
  "$(printf 'project_root=%q repo_url=%q push_remote_url=%q repo_ref=%q bash -lc %q' \
    "$project_root" "$repo_url" "$push_remote_url" "$repo_ref" "$remote_sync")" >&2

resource_id="$(docker inspect --format '{{.Id}}' "$name")"
emit_connection_result "$resource_id" "$port" "$project_root" "$ssh_user" "$ssh_host" "$ORCA_VM_KEY_FILE"
