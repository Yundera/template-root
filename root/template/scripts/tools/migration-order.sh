#!/bin/bash
# migration-order.sh - the box's side of a Yundera migration order.
#
#   key                     this box's migration public key (the mesh migrate.sh key)
#   store                   keep an order (JSON on stdin, already verified by the admin app)
#   status                  {"mode","running","order","run"} for the admin app
#   preflight               migrate.sh preflight against the order's target (JSON)
#   start [--by owner|auto] start the stored order now
#   run-due                 start it if the box is in auto mode, or the order is granted,
#                           and its notice has passed
#   cancel                  cancel the order, and the run if one is going
#   clear                   forget the order
#
# WHO DECIDES. The orchestrator signs an order (pcs-orchestrator
# doc/provider-migration.md); the admin app checks the signature, the host and
# the replay before anything reaches this script. This script only keeps the
# order and starts the stock mesh migrate.sh with it - with this box's own
# migration key. Nothing here lets Yundera log in anywhere.
#
# ORDER FILE ($ORDER_FILE, root 0600), written by `store`:
#   {"jti","kind":"start","reason","target":"migration@<ip>","targetHostKey",
#    "statusUrl","notBefore":<epoch>,"deadline":<epoch|0>,
#    "grantRef":"<rid>","granted":"<rid>",
#    "receivedAt":<epoch>,"state":"pending|started|cancelled",
#    "startedAt":<epoch>,"startedBy":"auto|owner"}
#
# GRANTED ORDERS. "granted" is written by the admin app, never by Yundera: it
# is the rid of the owner's permission (the Allow page, given when they asked
# for the change in the dashboard) that covered this order when it arrived. A
# granted order runs like an order on a box in auto mode, whatever
# PROVIDER_MIGRATION says: the owner already said yes to this very move.
#
# Exit: 0 ok, 1 failed, 2 bad input, 3 no order, 75 a migration is already running.

set -euo pipefail

YND_ROOT="/DATA/AppData/yundera"
YND_TEMPLATE="$YND_ROOT/template"
ORDER_DIR="$YND_ROOT/migration"
ORDER_FILE="$ORDER_DIR/order.json"
MIGRATE="/DATA/AppData/mesh/scripts/tools/migrate.sh"
MESH_STATUS="/DATA/AppData/mesh/data/migrate/status.json"
UNIT="mesh-migrate"

# shellcheck source=../library/provider-migration.sh disable=SC2034  # read by the library
PROVIDER_MIGRATION_PCS_ENV="$YND_ROOT/.pcs.env"
# shellcheck disable=SC2034
PROVIDER_MIGRATION_ENV_MGR="$YND_TEMPLATE/scripts/tools/env-file-manager.sh"
source "$YND_TEMPLATE/scripts/library/provider-migration.sh"

die() { echo "ERROR: $2" >&2; exit "$1"; }

# yq reads and writes the JSON (the mesh template requires it on every box).
field() { yq -p=json -o=yaml "($1) // \"\"" "$ORDER_FILE" 2>/dev/null; }

running() { systemctl is-active --quiet "$UNIT" 2>/dev/null; }

# Rewrite the order file with one yq expression, atomically.
update() {
    local tmp
    tmp="$(mktemp "$ORDER_DIR/.order.XXXXXX")"
    yq -p=json -o=json "$1" "$ORDER_FILE" >"$tmp"
    chmod 600 "$tmp"
    mv -f "$tmp" "$ORDER_FILE"
}

emit_state() { printf '{"state":"%s"}\n' "$1"; }

need_order() { [ -s "$ORDER_FILE" ] || die 3 "no migration order on this box"; }

cmd_store() {
    local input jti tmp k
    input="$(cat)"
    [ -n "$input" ] || die 2 "no order on stdin"
    for k in jti target targetHostKey statusUrl; do
        [ -n "$(yq -p=json ".$k // \"\"" <<<"$input" 2>/dev/null)" ] || die 2 "order has no $k"
    done
    jti="$(yq -p=json '.jti' <<<"$input")"
    mkdir -p "$ORDER_DIR"
    chmod 700 "$ORDER_DIR"
    if [ -s "$ORDER_FILE" ] && [ "$(field .jti)" = "$jti" ]; then
        emit_state "$(field .state)"
        return
    fi
    running && die 75 "a migration is already running on this box"
    tmp="$(mktemp "$ORDER_DIR/.order.XXXXXX")"
    yq -p=json -o=json ".state = \"pending\" | .receivedAt = $(date +%s) | del(.startedAt) | del(.startedBy)" <<<"$input" >"$tmp"
    chmod 600 "$tmp"
    mv -f "$tmp" "$ORDER_FILE"
    emit_state pending
}

cmd_start() {
    local by="${1:-owner}" rc=0 out
    case "$by" in owner|auto) ;; *) die 2 "--by must be owner or auto" ;; esac
    need_order
    case "$(field .state)" in
        pending) ;;
        started)   running && { emit_state started; return; } ;;
        cancelled) die 1 "this order was cancelled" ;;
    esac
    running && die 75 "a migration is already running on this box"
    out="$(bash "$MIGRATE" start --to "$(field .target)" --host-key "$(field .targetHostKey)" \
        --status-url "$(field .statusUrl)" 2>&1)" || rc=$?
    case "$rc" in
        0)  update ".state = \"started\" | .startedAt = $(date +%s) | .startedBy = \"$by\""
            emit_state started ;;
        75) die 75 "a migration is already running on this box" ;;
        *)  echo "$out" >&2; die 1 "migrate.sh start failed (exit $rc)" ;;
    esac
}

cmd_run_due() {
    local nb now
    [ -s "$ORDER_FILE" ] || { echo "No migration order"; return 0; }
    [ "$(field .state)" = "pending" ] || { echo "Migration order already $(field .state)"; return 0; }
    if [ "$(provider_migration_mode)" != "auto" ] && [ -z "$(field .granted)" ]; then
        echo "Migration order waiting for the owner's approval (PROVIDER_MIGRATION=approve)"
        return 0
    fi
    nb="$(field .notBefore)"; nb="${nb//[^0-9]/}"; now="$(date +%s)"
    if [ "${nb:-0}" -gt "$now" ]; then
        echo "Migration order due at $(date -u -d "@$nb" '+%Y-%m-%d %H:%M UTC')"
        return 0
    fi
    cmd_start auto
}

cmd_cancel() {
    need_order
    if running; then bash "$MIGRATE" cancel >/dev/null || die 1 "migrate.sh cancel failed"; fi
    update '.state = "cancelled"'
    emit_state cancelled
}

cmd_status() {
    local order="null" run="null" is_running=false
    [ -s "$ORDER_FILE" ] && order="$(yq -p=json -o=json -I=0 '.' "$ORDER_FILE")"
    [ -s "$MESH_STATUS" ] && run="$(yq -p=json -o=json -I=0 '.' "$MESH_STATUS")"
    running && is_running=true
    printf '{"mode":"%s","running":%s,"order":%s,"run":%s}\n' "$(provider_migration_mode)" "$is_running" "$order" "$run"
}

cmd_preflight() {
    need_order
    bash "$MIGRATE" preflight --to "$(field .target)" --host-key "$(field .targetHostKey)" --json
}

[ "$(id -u)" -eq 0 ] || die 1 "migration-order.sh must be run as root"
[ -f "$MIGRATE" ] || die 1 "the mesh migrate.sh is not on this box ($MIGRATE)"

case "${1:-}" in
    key)       bash "$MIGRATE" key | tail -n1 ;;
    store)     cmd_store ;;
    status)    cmd_status ;;
    preflight) cmd_preflight ;;
    start)
        by=owner
        if [ "${2:-}" = "--by" ]; then by="${3:-}"; fi
        cmd_start "$by" ;;
    run-due)   cmd_run_due ;;
    cancel)    cmd_cancel ;;
    clear)     rm -f "$ORDER_FILE"; emit_state none ;;
    *)
        sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//' >&2
        exit 2 ;;
esac
