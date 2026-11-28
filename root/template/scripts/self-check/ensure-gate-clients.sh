#!/bin/bash
# ensure-gate-clients.sh - an OIDC client at the box's Dex for this template's gates.
#
# admin (the yundera stack) and kopia run AppShield 5.0 in static mode, each with a
# client of its own registered at the mesh template's auth-registrar (RFC 7591,
# library/oidc-gate.sh — the same file as the mesh template's). The stack-up scripts
# register their gate before their `up` when they can; this is the catch-up for what
# they could not (a box whose registrar or Dex came up later), and recreates a gate
# whose client changed. The mesh template does the same for its own gates.
#
# ORDERING: after ensure-user-compose-stack-up.sh and ensure-kopia-stack.sh.
set -euo pipefail

YND_ROOT="/DATA/AppData/yundera"
YND_TEMPLATE="$YND_ROOT/template"
# shellcheck disable=SC1091
source "$YND_TEMPLATE/scripts/library/log.sh"
# shellcheck disable=SC1091
source "$YND_TEMPLATE/scripts/library/gates.sh"

if ! ynd_gates_possible; then
    log_info "auth-registrar is not running yet; admin and kopia keep their current client"
    exit 0
fi

FAILED=0
gate() {
    local name="$1" env="$2" dir="$3" rc=0
    [ -f "$dir/docker-compose.yml" ] || return 0
    ynd_register_gate "$name" "$env" || rc=$?
    case "$rc" in
        0) [ "$OIDC_GATE_CHANGED" = 1 ] && { oidc_gate_apply "$env" "$(oidc_gate_prefix "$name")" "$dir" "$name" || FAILED=1; } ;;
        2) ;; # no Dex yet: expected on an unclaimed box
        *) FAILED=1 ;;
    esac
    return 0
}

gate admin "$YND_ROOT/.stack.env" "$YND_ROOT"
gate kopia /DATA/AppData/kopia/.stack.env /DATA/AppData/kopia

exit "$FAILED"
