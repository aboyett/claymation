#!/usr/bin/env bash
# Shared helpers for the local Docker SSH recipe. Source after set -euo pipefail.

ORCA_VM_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ORCA_VM_REPO_ROOT="$(cd "$ORCA_VM_SCRIPT_DIR/../.." && pwd)"
ORCA_VM_STATE_FILE="$ORCA_VM_SCRIPT_DIR/docker-ssh-state.json"
ORCA_VM_KEY_FILE="$ORCA_VM_SCRIPT_DIR/orca-docker-ssh-key"

json_value() {
  node -e '
    const fs = require("fs");
    const [file, key] = process.argv.slice(1);
    try {
      const state = JSON.parse(fs.readFileSync(file, "utf8"));
      process.stdout.write(state[key] == null ? "" : String(state[key]));
    } catch {}
  ' "$ORCA_VM_STATE_FILE" "$1"
}

env_value() {
  local name="$1"
  if [ -n "${!name:-}" ]; then
    printf '%s' "${!name}"
  fi
}

resolve_value() {
  local env_name="$1" state_key="$2" fallback="${3:-}" value
  value="$(env_value "$env_name")"
  if [ -z "$value" ]; then
    value="$(json_value "$state_key")"
  fi
  printf '%s' "${value:-$fallback}"
}

merge_state() {
  node -e '
    const fs = require("fs");
    const [file, ...pairs] = process.argv.slice(1);
    let state = {};
    try { state = JSON.parse(fs.readFileSync(file, "utf8")); } catch {}
    for (let i = 0; i < pairs.length; i += 2) state[pairs[i]] = pairs[i + 1];
    fs.writeFileSync(file, JSON.stringify(state, null, 2) + "\n");
  ' "$ORCA_VM_STATE_FILE" "$@"
}

ensure_ssh_key() {
  if [ ! -f "$ORCA_VM_KEY_FILE" ]; then
    ssh-keygen -q -t ed25519 -N '' -C 'orca-docker-ssh' -f "$ORCA_VM_KEY_FILE"
  fi
  chmod 600 "$ORCA_VM_KEY_FILE"
  if [ ! -f "$ORCA_VM_KEY_FILE.pub" ]; then
    ssh-keygen -y -f "$ORCA_VM_KEY_FILE" > "$ORCA_VM_KEY_FILE.pub"
  fi
  chmod 644 "$ORCA_VM_KEY_FILE.pub"
}

container_name_for() {
  node -e '
    const raw = process.argv[1] || "";
    const name = raw.replace(/[^a-zA-Z0-9_.-]/g, "-").slice(0, 63);
    process.stdout.write(name);
  ' "$1"
}

json_field_from_payload() {
  local payload="$1" path="$2" fallback="${3:-}"
  node -e '
    const [payload, path, fallback] = process.argv.slice(1);
    let value = {};
    try { value = JSON.parse(payload || "{}"); } catch {}
    for (const key of path.split(".")) value = value?.[key];
    process.stdout.write(value == null ? fallback : String(value));
  ' "$payload" "$path" "$fallback"
}

lifecycle_resource_id() {
  local payload="$1" resource_id recipe_id instance_id name
  resource_id="$(json_field_from_payload "$payload" 'recipeResult.userData.resourceId' '')"
  if [ -n "$resource_id" ]; then
    printf '%s' "$resource_id"
    return
  fi
  recipe_id="$(json_field_from_payload "$payload" recipeId docker-ssh)"
  instance_id="$(json_field_from_payload "$payload" instanceId '')"
  [ -n "$instance_id" ] || return 0
  name="$(container_name_for "orca-${recipe_id}-${instance_id}")"
  docker ps -aq -f "name=^/${name}$" | head -n 1
}

emit_connection_result() {
  local resource_id="$1" port="$2" project_root="$3" ssh_user="$4" ssh_host="$5" key_file="$6"
  node -e '
    const [resourceId, port, projectRoot, username, host, identityFile] = process.argv.slice(1);
    const result = {
      schemaVersion: 1,
      connection: {
        type: "ssh",
        projectRoot,
        target: {
          label: "local-docker-ssh",
          host,
          port: Number(port),
          username,
          identityFile,
          identitiesOnly: true
        }
      },
      userData: { provider: "docker", resourceId }
    };
    process.stdout.write(JSON.stringify(result));
  ' "$resource_id" "$port" "$project_root" "$ssh_user" "$ssh_host" "$key_file"
}
