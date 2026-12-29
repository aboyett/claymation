#!/usr/bin/env bash
# Shared helpers for the local Docker SSH recipe. Source after set -euo pipefail.

ORCA_VM_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ORCA_VM_STATE_FILE="$ORCA_VM_SCRIPT_DIR/docker-ssh-state.json"
ORCA_VM_KEY_FILE="$ORCA_VM_SCRIPT_DIR/orca-docker-ssh-key"

json_value() {
  node -e '
    const fs = require("fs");
    const [file, key] = process.argv.slice(1);
    const state = JSON.parse(fs.readFileSync(file, "utf8"));
    process.stdout.write(state[key] == null ? "" : String(state[key]));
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
    if (fs.existsSync(file)) {
      state = JSON.parse(fs.readFileSync(file, "utf8"));
    }
    for (let i = 0; i < pairs.length; i += 2) state[pairs[i]] = pairs[i + 1];
    const tmp = `${file}.tmp.${process.pid}`;
    fs.writeFileSync(tmp, JSON.stringify(state, null, 2) + "\n");
    fs.renameSync(tmp, file);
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

published_port() {
  docker port "$1" 22/tcp 2>/dev/null | head -n 1 | sed -E 's/.*:([0-9]+)$/\1/' || true
}

read_host_key() {
  local container="$1" key
  key="$(docker exec "$container" cat /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || true)"
  if [ -z "$key" ]; then
    key="$(docker cp "$container:/etc/ssh/ssh_host_ed25519_key.pub" - 2>/dev/null | tar -xOf - 2>/dev/null || true)"
  fi
  printf '%s' "$key"
}

metadata_file() {
  printf '%s/.cache/orca-docker-ssh/%s.json' "$HOME" "$1"
}

write_metadata() {
  local resource_id="$1" host="$2" port="$3" host_key="$4" dir file
  dir="$HOME/.cache/orca-docker-ssh"
  mkdir -p "$dir"
  chmod 700 "$dir"
  file="$(metadata_file "$resource_id")"
  node -e '
    const fs = require("fs");
    const [file, host, port, hostKey] = process.argv.slice(1);
    const tmp = `${file}.tmp.${process.pid}`;
    fs.writeFileSync(tmp, JSON.stringify({ host, port: Number(port), hostKey }) + "\n");
    fs.renameSync(tmp, file);
  ' "$file" "$host" "$port" "$host_key"
}

metadata_read() {
  local file
  file="$(metadata_file "$1")"
  if [ ! -f "$file" ]; then
    return 0
  fi
  node -e '
    const fs = require("fs");
    const [file, key] = process.argv.slice(1);
    const data = JSON.parse(fs.readFileSync(file, "utf8"));
    process.stdout.write(data[key] == null ? "" : String(data[key]));
  ' "$file" "$2"
}

remove_metadata() {
  rm -f "$(metadata_file "$1")"
}

upsert_known_host() {
  local container="$1" host="$2" port="$3" key="" known_hosts="$HOME/.ssh/known_hosts" _
  for _ in $(seq 1 100); do
    key="$(read_host_key "$container")"
    if [ -n "$key" ]; then
      break
    fi
    sleep 0.2
  done
  if [ -z "$key" ]; then
    return 1
  fi
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  touch "$known_hosts"
  chmod 600 "$known_hosts"
  ssh-keygen -R "[$host]:$port" -f "$known_hosts" >/dev/null 2>&1 || true
  printf '[%s]:%s %s\n' "$host" "$port" "$key" >> "$known_hosts"
  write_metadata "$container" "$host" "$port" "$key"
}

remove_known_host() {
  local host="$1" port="$2" known_hosts="$HOME/.ssh/known_hosts"
  if [ -f "$known_hosts" ]; then
    ssh-keygen -R "[$host]:$port" -f "$known_hosts" >/dev/null 2>&1 || true
  fi
}

run_ssh() {
  local port="$1" user="$2" host="$3"
  shift 3
  ssh -i "$ORCA_VM_KEY_FILE" -p "$port" -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -o IdentitiesOnly=yes -o UserKnownHostsFile="$HOME/.ssh/known_hosts" \
    -o ConnectTimeout=5 "${user}@${host}" "$@"
}

wait_for_ssh() {
  local port="$1" user="$2" host="$3" _
  for _ in $(seq 1 60); do
    if run_ssh "$port" "$user" "$host" true >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done
  return 1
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
