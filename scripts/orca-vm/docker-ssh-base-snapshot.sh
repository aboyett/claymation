#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

log() { printf '%s\n' "$*" >&2; }

base_name="$(resolve_value BASE_NAME baseName claymation)"
base_tag="orca-${base_name}-base:latest"

log "Building base image ${base_tag}..."
docker build --load -t "$base_tag" -f "$ORCA_VM_SCRIPT_DIR/Dockerfile" "$ORCA_VM_SCRIPT_DIR" >&2

base_id="$(docker image inspect "$base_tag" --format '{{.Id}}')"
if [ -z "$base_id" ]; then
  log "Could not resolve the base image id."
  exit 1
fi

merge_state baseName "$base_name" snapshotId "$base_id" authSourceSnapshotId ""
cat "$ORCA_VM_STATE_FILE"
