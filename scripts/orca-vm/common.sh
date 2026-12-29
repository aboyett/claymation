#!/usr/bin/env bash
# Shared helpers for the local Docker SSH recipe. Source after set -euo pipefail.

ORCA_VM_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ORCA_VM_STATE_FILE="$ORCA_VM_SCRIPT_DIR/docker-ssh-state.json"
ORCA_VM_KEY_FILE="$ORCA_VM_SCRIPT_DIR/orca-docker-ssh-key"
ORCA_VM_STATE_TOOL="$ORCA_VM_SCRIPT_DIR/state.mjs"

json_value() {
  node "$ORCA_VM_STATE_TOOL" get "$ORCA_VM_STATE_FILE" "$1"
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

container_name_for() {
  node "$ORCA_VM_STATE_TOOL" name "$1"
}

json_field_from_payload() {
  node "$ORCA_VM_STATE_TOOL" field "$1" "$2" "${3:-}"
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

with_lock() {
  local name="$1"; shift
  local dir="$HOME/.cache/orca-docker-ssh/locks" lock i=0 pid
  mkdir -p "$dir"
  lock="$dir/$name.lock"
  while ! mkdir "$lock" 2>/dev/null; do
    pid="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      rm -rf "$lock"
      continue
    fi
    i=$((i + 1))
    if [ "$i" -ge 200 ]; then
      echo "Timed out waiting for lock ${name}" >&2
      return 1
    fi
    sleep 0.05
  done
  printf '%s' "$$" > "$lock/pid"
  local rc=0
  "$@" || rc=$?
  rm -rf "$lock"
  return "$rc"
}

ensure_ssh_key_impl() {
  local tmp="${ORCA_VM_KEY_FILE}.tmp.$$" derived
  if [ -f "$ORCA_VM_KEY_FILE" ]; then
    if derived="$(ssh-keygen -y -f "$ORCA_VM_KEY_FILE" 2>/dev/null)"; then
      if [ "$(cat "$ORCA_VM_KEY_FILE.pub" 2>/dev/null || true)" != "$derived" ]; then
        printf '%s\n' "$derived" > "$ORCA_VM_KEY_FILE.pub"
      fi
      chmod 600 "$ORCA_VM_KEY_FILE"
      chmod 644 "$ORCA_VM_KEY_FILE.pub"
      return 0
    fi
  fi
  rm -f "$ORCA_VM_KEY_FILE" "$ORCA_VM_KEY_FILE.pub" "$tmp" "$tmp.pub"
  ssh-keygen -q -t ed25519 -N '' -C 'orca-docker-ssh' -f "$tmp"
  mv "$tmp.pub" "$ORCA_VM_KEY_FILE.pub"
  mv "$tmp" "$ORCA_VM_KEY_FILE"
  chmod 644 "$ORCA_VM_KEY_FILE.pub"
  chmod 600 "$ORCA_VM_KEY_FILE"
}

ensure_ssh_key() {
  with_lock ssh-key ensure_ssh_key_impl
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
  local dir="$HOME/.cache/orca-docker-ssh"
  mkdir -p "$dir"
  chmod 700 "$dir"
  node "$ORCA_VM_STATE_TOOL" metadata-set "$(metadata_file "$1")" "$2" "$3" "$4"
}

metadata_read() {
  local file
  file="$(metadata_file "$1")"
  if [ ! -f "$file" ]; then
    return 0
  fi
  node "$ORCA_VM_STATE_TOOL" metadata-get "$file" "$2"
}

remove_metadata() {
  rm -f "$(metadata_file "$1")"
}

upsert_known_host_impl() {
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

upsert_known_host() {
  with_lock known_hosts upsert_known_host_impl "$@"
}

remove_known_host_impl() {
  local host="$1" port="$2" known_hosts="$HOME/.ssh/known_hosts"
  if [ -f "$known_hosts" ]; then
    ssh-keygen -R "[$host]:$port" -f "$known_hosts" >/dev/null 2>&1 || true
  fi
}

remove_known_host() {
  with_lock known_hosts remove_known_host_impl "$@"
}

remove_known_host_if_matches() {
  local host="$1" port="$2" expected_key="$3" known_hosts="$HOME/.ssh/known_hosts"
  [ -n "$expected_key" ] || return 0
  [ -f "$known_hosts" ] || return 0
  if grep -qxF "[$host]:$port $expected_key" "$known_hosts"; then
    remove_known_host "$host" "$port"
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
  node "$ORCA_VM_STATE_TOOL" emit "$1" "$2" "$3" "$4" "$5" "$6"
}
