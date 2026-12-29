#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

log() { printf '%s\n' "$*" >&2; }

instance_id="${ORCA_VM_INSTANCE_ID:-$(node -e 'process.stdout.write(require("crypto").randomUUID())')}"
recipe_id="${ORCA_RECIPE_ID:-docker-ssh}"
name="$(container_name_for "orca-${recipe_id}-${instance_id}")"

base_name="$(resolve_value BASE_NAME baseName claymation)"
base_tag="orca-${base_name}-base:latest"
auth_image="$(env_value DOCKER_SSH_IMAGE)"
if [ -z "$auth_image" ]; then
  auth_image="orca-${base_name}-auth:latest"
fi
if ! docker image inspect "$auth_image" >/dev/null 2>&1; then
  log "Authenticated image not found: ${auth_image}. Run docker-ssh-base-snapshot.sh and docker-ssh-base-auth.sh first."
  exit 1
fi

auth_base_id="$(docker image inspect "$auth_image" --format '{{index .Config.Labels "org.orca.base-image-id"}}' 2>/dev/null || true)"
if [ -z "$auth_base_id" ]; then
  log "Authenticated image is missing its base-image label: ${auth_image}."
  exit 1
fi
if ! base_id="$(docker image inspect "$base_tag" --format '{{.Id}}' 2>/dev/null)"; then
  log "Base image tag not found: ${base_tag}. Run docker-ssh-base-snapshot.sh first."
  exit 1
fi
if [ "$auth_base_id" != "$base_id" ]; then
  log "Authenticated image was built from an older base image. Re-run docker-ssh-base-snapshot.sh and docker-ssh-base-auth.sh."
  exit 1
fi

if docker inspect "$name" >/dev/null 2>&1; then
  log "Container already exists: ${name}. Destroy it or retry with a new instance id."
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

created=0
entry_port=""
resource_id=""
cleanup_on_error() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ -n "$entry_port" ]; then
      remove_known_host "$ssh_host" "$entry_port"
    fi
    if [ -n "$resource_id" ]; then
      remove_metadata "$resource_id"
    fi
    if [ "$created" = 1 ]; then
      docker rm -f "${resource_id:-$name}" >/dev/null 2>&1 || true
    fi
  fi
}
trap cleanup_on_error EXIT

log "Starting container ${name} from ${auth_image}..."
docker run -d --name "$name" -p 127.0.0.1::22 \
  -e "ORCA_SSH_PUBLIC_KEY=$pubkey" "$auth_image" >/dev/null
created=1
resource_id="$(docker inspect --format '{{.Id}}' "$name")"

port=""
for _ in $(seq 1 50); do
  port="$(published_port "$name")"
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

if ! upsert_known_host "$resource_id" "$ssh_host" "$port"; then
  log "Container did not generate an SSH host key."
  docker logs "$name" >&2 || true
  exit 1
fi
entry_port="$port"

if ! wait_for_ssh "$port" "$ssh_user" "$ssh_host"; then
  log "SSH did not become ready on ${ssh_host}:${port}."
  docker logs "$name" >&2 || true
  run_ssh "$port" "$ssh_user" "$ssh_host" true >&2 || true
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
run_ssh "$port" "$ssh_user" "$ssh_host" \
  "$(printf 'project_root=%q repo_url=%q push_remote_url=%q repo_ref=%q bash -lc %q' \
    "$project_root" "$repo_url" "$push_remote_url" "$repo_ref" "$remote_sync")" >&2

emit_connection_result "$resource_id" "$port" "$project_root" "$ssh_user" "$ssh_host" "$ORCA_VM_KEY_FILE"
