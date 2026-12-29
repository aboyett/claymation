#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

log() { printf '%s\n' "$*" >&2; }

mode="${1:-run}"
base_name="$(resolve_value BASE_NAME baseName claymation)"
auth_name="orca-${base_name}-auth"
auth_tag="orca-${base_name}-auth:latest"
source_id="$(resolve_value DOCKER_SSH_SOURCE_IMAGE snapshotId '')"

if [ -z "$source_id" ]; then
  log "No base snapshot id in state. Run docker-ssh-base-snapshot.sh first."
  exit 1
fi
if ! docker image inspect "$source_id" >/dev/null 2>&1; then
  log "Base image not found: ${source_id}"
  exit 1
fi

ensure_ssh_key
pubkey="$(cat "$ORCA_VM_KEY_FILE.pub")"

KEEP_ON_ERROR=0
cleanup_on_error() {
  local rc=$?
  if [ "$rc" -ne 0 ] && [ "$KEEP_ON_ERROR" != 1 ]; then
    docker rm -f "$auth_name" >/dev/null 2>&1 || true
  fi
}
trap cleanup_on_error EXIT

if [ -z "$(docker ps -a --format '{{.Names}}' | grep -Fx "$auth_name" || true)" ]; then
  log "Starting auth container ${auth_name} from ${source_id}..."
  docker run -d --name "$auth_name" -e "ORCA_SSH_PUBLIC_KEY=$pubkey" "$source_id" >/dev/null
else
  docker start "$auth_name" >/dev/null
fi

if ! docker exec -u orca -e HOME=/home/orca -w /home/orca "$auth_name" \
  gh auth status >/dev/null 2>&1; then
  token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  if [ -z "$token" ]; then
    token="$(gh auth token 2>/dev/null || true)"
  fi
  if [ -z "$token" ]; then
    log "No GitHub token found. Set GH_TOKEN/GITHUB_TOKEN or log in with gh auth login on this desktop."
    exit 1
  fi
  printf '%s' "$token" | docker exec -i -u orca -e HOME=/home/orca -w /home/orca \
    "$auth_name" bash -lc \
    'gh auth login --with-token --hostname github.com && gh auth setup-git --hostname github.com' >&2
  unset token
fi

docker exec -u orca -e HOME=/home/orca -w /home/orca "$auth_name" \
  gh auth status >&2

log "Importing LocalLLM credential from desktop opencode..."
if ! opencode auth export litellm 2>/dev/null | \
  docker exec -i -u orca -e HOME=/home/orca -w /home/orca "$auth_name" \
  bash -lc 'opencode auth import' >&2; then
  log "Could not import the LocalLLM credential. Check that 'opencode auth export litellm' works on this desktop."
  exit 1
fi

litellm_authed() {
  docker exec -u orca -e HOME=/home/orca -w /home/orca "$auth_name" \
    bash -lc 'opencode auth list --format json' 2>/dev/null | node -e '
      let input = "";
      process.stdin.on("data", chunk => input += chunk);
      process.stdin.on("end", () => {
        try {
          const list = JSON.parse(input);
          const litellm = list.find(item => item.id === "litellm");
          process.exit(litellm && litellm.connections && litellm.connections.length > 0 ? 0 : 1);
        } catch {
          process.exit(1);
        }
      });
    '
}

if ! litellm_authed; then
  log "LocalLLM credential verification failed in ${auth_name}."
  exit 1
fi

if [ "$mode" = "--prepare" ]; then
  log "LocalLLM credential imported into ${auth_name}."
  exit 0
fi

log "Stopping and committing authenticated image ${auth_tag}..."
docker exec -u root "$auth_name" \
  bash -lc 'rm -f /etc/ssh/ssh_host_* /home/orca/.ssh/authorized_keys' >&2
docker stop "$auth_name" >/dev/null
new_id="$(docker commit \
  --change='ENTRYPOINT ["/usr/local/bin/orca-docker-ssh-entrypoint"]' \
  "$auth_name" "$auth_tag" | tail -n 1)"
if [ -z "$new_id" ]; then
  log "docker commit did not return an image id."
  exit 1
fi

entrypoint="$(docker image inspect "$new_id" --format '{{json .Config.Entrypoint}}')"
if [ "$entrypoint" != '["/usr/local/bin/orca-docker-ssh-entrypoint"]' ]; then
  log "Unexpected auth image entrypoint: ${entrypoint}"
  exit 1
fi

merge_state snapshotId "$new_id" authSourceSnapshotId "$source_id"
docker rm -f "$auth_name" >/dev/null 2>&1 || true
cat "$ORCA_VM_STATE_FILE"
