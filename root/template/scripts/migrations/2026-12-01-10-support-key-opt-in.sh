#!/bin/bash
# Migration: keep the support key on boxes that had it by default
#
# Up to this template version the Yundera support SSH key was OPT-OUT: an absent
# or empty ENSURE_SUPPORT_KEY meant "ensure", and every box carried the key. It is
# now OPT-IN (library/support-key.sh): only true / 1 / yes / on authorizes it.
#
# Flipping the default must not quietly take support access away from boxes
# that already have it — the orchestrator's migrations (Path C) and support rely
# on it, and the owner never said no. So an existing box whose flag would have
# read as "on" under the old polarity gets ENSURE_SUPPORT_KEY=true written out,
# which reads as "on" under the new one too. A box that opted out explicitly
# (false / 0 / no / off) keeps its value. The owner can still turn the key off
# from the Features panel, which removes it (tools/feature-support-key.sh).
#
# NO-OP ON A FRESH INSTALL. Migrations also run during a create (os-init.sh's
# self-check runs ensure-template-sync.sh), and a new box must start opted out.
# Two independent guards: PCS_PROVISIONING=1 (exported by os-init.sh for that
# self-check), and an empty admin authorized_keys — a fresh opted-out box has no
# key there, while every existing box with the old default has the support key.

set -euo pipefail

MIGRATION_NAME="$(basename "$0")"
MARKER_FILE="/DATA/AppData/yundera/migration-markers/$(basename "$0" .sh).marker"
PCS_ENV="/DATA/AppData/yundera/.pcs.env"
ADMIN_KEYS="/home/admin/.ssh/authorized_keys"

# Migrations run from the newly-downloaded tree, before it is synced over the
# live one: take the library from beside this script, not from the live tree.
# shellcheck source=../library/support-key.sh
source "$(dirname "$0")/../library/support-key.sh"

echo "Starting migration: $MIGRATION_NAME"
mkdir -p "$(dirname "$MARKER_FILE")"

if [ -f "$MARKER_FILE" ]; then
    echo "Migration $MIGRATION_NAME already applied, skipping"
    exit 0
fi

mark() {
    echo "Migration completed at: $(date -u +%Y-%m-%dT%H:%M:%SZ) - $1" > "$MARKER_FILE"
    echo "$1"
    echo "Migration $MIGRATION_NAME completed successfully"
    exit 0
}

if [ "${PCS_PROVISIONING:-0}" = "1" ]; then
    mark "Fresh install (PCS_PROVISIONING=1) - support key stays opt-in"
fi
if [ ! -f "$PCS_ENV" ]; then
    mark "No $PCS_ENV - nothing to carry over"
fi

raw="$(support_key_flag)"
case "$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    false|0|no|off)
        mark "ENSURE_SUPPORT_KEY='$raw' - owner opted out explicitly, left as is"
        ;;
    true|1|yes|on)
        mark "ENSURE_SUPPORT_KEY='$raw' - already opted in"
        ;;
esac

if [ ! -s "$ADMIN_KEYS" ]; then
    mark "$ADMIN_KEYS empty - no support key to keep, box stays opt-in (off)"
fi

"$SUPPORT_KEY_ENV_MGR" set ENSURE_SUPPORT_KEY true "$PCS_ENV" >/dev/null
if ! support_key_opted_in; then
    echo "Error: could not write ENSURE_SUPPORT_KEY=true to $PCS_ENV"
    exit 1
fi
mark "ENSURE_SUPPORT_KEY was '$raw' (on by the old default) - wrote ENSURE_SUPPORT_KEY=true to keep support access"
