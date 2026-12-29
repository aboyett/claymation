#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

log() { printf '%s\n' "$*" >&2; }

base_name="$(resolve_value BASE_NAME baseName claymation)"
base_tag="orca-${base_name}-base:latest"

log "Building base image ${base_tag}..."
docker build --load -t "$base_tag" -f "$ORCA_VM_SCRIPT_DIR/Dockerfile" "$ORCA_VM_SCRIPT_DIR" >&2

if ! docker image inspect "$base_tag" >/dev/null 2>&1; then
  log "Could not resolve the base image ${base_tag}."
  exit 1
fi

merge_state baseName "$base_name" baseImage "$base_tag" authImage "" snapshotId "$base_tag" authSourceSnapshotId ""
cat "$ORCA_VM_STATE_FILE"
