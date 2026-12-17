#!/bin/bash
# Migration: carry semi-transient state from bind mounts into named volumes
#
# doc/volumes.md: a bind mount under /DATA/AppData means "this matters" (carried by a
# migration, backed up where the stack is); a named volume means "nice to keep, fine to
# lose". This release moves the yundera and kopia stacks' semi-transient state out:
#
#   yundera  admin/gate-data   -> yundera_admin-gate-data  (admin gate sessions)
#   kopia    gate-data         -> kopia_gate-data          (kopia gate sessions)
#
# NOT admin-app's own admin/ folder: it holds migration-grants.json (the owner's
# permissions for migration requests) and migration-orders.json (what keeps a
# re-pushed order from running twice), which must travel with the box.
#
# COPIED, NOT MOVED: it runs before the new compose files are synced, while the
# running containers still bind the old paths. The sources stay as they are, read by
# nothing once the stacks are recreated later in this self-check; a later release
# removes them. Copied at all (the policy would allow a fresh start) so the release
# signs nobody out.
#
# A no-op on a fresh install (nothing to copy) and on a re-run (the volumes exist).
# A failed copy fails the migration and keeps the box on its current template.
set -euo pipefail

MIGRATION_NAME="$(basename "$0")"
MARKER_FILE="/DATA/AppData/yundera/migration-markers/$(basename "$0" .sh).marker"
YND_ROOT="/DATA/AppData/yundera"

echo "Starting migration: $MIGRATION_NAME"
mkdir -p "$(dirname "$MARKER_FILE")"
if [ -f "$MARKER_FILE" ]; then
    echo "Migration $MIGRATION_NAME already applied, skipping"
    exit 0
fi

# Migrations run from the newly-downloaded tree, before it is synced over the live
# one: take the library from beside this script.
# shellcheck source=../library/stacks.sh
source "$(dirname "$0")/../library/stacks.sh"

if ! command -v docker >/dev/null 2>&1; then
    echo "No docker on this host - nothing to carry over"
    exit 0
fi

adopt_dir_into_volume yundera admin-gate-data "$YND_ROOT/admin/gate-data"
adopt_dir_into_volume kopia gate-data "/DATA/AppData/kopia/gate-data"


# The admin gate runs as 65534. ensure-user-compose-stack-up.sh chowned its folder to
# that uid on every run, so the copy is normally owned right already; this covers a box
# where it was not.
GATE_VOL="$(docker volume inspect -f '{{.Mountpoint}}' yundera_admin-gate-data 2>/dev/null || true)"
if [ -n "$GATE_VOL" ]; then
    chown -R 65534:65534 "$GATE_VOL"
fi

echo "Migration completed at: $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MARKER_FILE"
echo "Migration $MIGRATION_NAME completed successfully"
