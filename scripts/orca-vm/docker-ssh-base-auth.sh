#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

log() { printf '%s\n' "$*" >&2; }

if [ "$#" -gt 0 ]; then
  log "Unknown argument: $1"
  exit 2
fi

local_llm_base_url="${LOCALLLM_BASE_URL:-}"
if [ -z "$local_llm_base_url" ]; then
  log "LOCALLLM_BASE_URL must be set to the LiteLLM /v1 endpoint."
  exit 1
fi

base_name="$(resolve_value BASE_NAME baseName claymation)"
base_tag="orca-${base_name}-base:latest"
auth_name="orca-${base_name}-auth-$$"
auth_tag="orca-${base_name}-auth:latest"

if ! base_id="$(docker image inspect "$base_tag" --format '{{.Id}}' 2>/dev/null)"; then
  log "Base image tag not found: ${base_tag}. Run docker-ssh-base-snapshot.sh first."
  exit 1
fi
source_ref="${DOCKER_SSH_SOURCE_IMAGE:-$base_tag}"
if ! source_id="$(docker image inspect "$source_ref" --format '{{.Id}}' 2>/dev/null)"; then
  log "Base image not found: ${source_ref}."
  exit 1
fi
if [ "$source_id" != "$base_id" ]; then
  log "DOCKER_SSH_SOURCE_IMAGE (${source_ref}) does not match ${base_tag}. Rebuild the base image instead."
  exit 1
fi

cleanup_auth_container() {
  docker rm -f "$auth_name" >/dev/null 2>&1 || true
}
trap cleanup_auth_container EXIT

docker rm -f "$auth_name" >/dev/null 2>&1 || true
log "Starting auth container ${auth_name} from ${base_tag}..."
docker run -d --name "$auth_name" "$base_id" >/dev/null

if ! docker exec -u orca -e HOME=/home/orca -e LOCALLLM_BASE_URL="$local_llm_base_url" "$auth_name" \
  node -e '
    const fs = require("fs");
    const file = process.env.HOME + "/.config/opencode/opencode.json";
    const url = process.env.LOCALLLM_BASE_URL;
    const text = fs.readFileSync(file, "utf8");
    if (!text.includes("__LOCALLLM_BASE_URL__")) process.exit(1);
    fs.writeFileSync(file, text.replaceAll("__LOCALLLM_BASE_URL__", url));
  '; then
  log "Failed to render LOCALLLM_BASE_URL into OpenCode config."
  exit 1
fi

if ! docker exec -u orca -e HOME=/home/orca -w /home/orca "$auth_name" \
  gh auth status >/dev/null 2>&1; then
  token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  if [ -z "$token" ]; then
    token="$(gh auth token --hostname github.com 2>/dev/null || true)"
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

log "Stopping and committing authenticated image ${auth_tag}..."
docker exec -u root "$auth_name" \
  bash -lc 'rm -f /etc/ssh/ssh_host_* /home/orca/.ssh/authorized_keys' >&2
docker stop "$auth_name" >/dev/null
new_id="$(docker commit \
  --change 'ENTRYPOINT ["/usr/local/bin/orca-docker-ssh-entrypoint"]' \
  --change "LABEL org.orca.base-image-id=${source_id}" \
  "$auth_name" | tail -n 1)"
if [ -z "$new_id" ]; then
  log "docker commit did not return an image id."
  exit 1
fi

entrypoint="$(docker image inspect "$new_id" --format '{{json .Config.Entrypoint}}')"
if [ "$entrypoint" != '["/usr/local/bin/orca-docker-ssh-entrypoint"]' ]; then
  log "Unexpected auth image entrypoint: ${entrypoint}"
  exit 1
fi

docker tag "$new_id" "$auth_tag"
cat "$ORCA_VM_STATE_FILE"
