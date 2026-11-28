#!/bin/bash
# gates.sh - this template's AppShield gates (admin, kopia) as OIDC clients of the
# box's Dex. The work is library/oidc-gate.sh, shared verbatim with the mesh template;
# this file only says where this template's routing facts come from (the mesh .env:
# ROUTING_DOMAINS, DOMAIN, MESH_PRIMARY_FORM, DEFAULT_SERVICE_HOST).
#
# Expects log.sh to be sourced already.

YND_ROOT="${YND_ROOT:-/DATA/AppData/yundera}"
YND_TEMPLATE="${YND_TEMPLATE:-$YND_ROOT/template}"
# shellcheck disable=SC1091
source "$YND_TEMPLATE/scripts/library/stacks.sh"
# shellcheck disable=SC1091
source "$YND_TEMPLATE/scripts/library/mesh.sh"
OIDC_GATE_ENV_MGR="$YND_TEMPLATE/scripts/tools/env-file-manager.sh"
OIDC_GATE_TOKEN_FILE="${DATA_ROOT:-/DATA}/AppData/auth/.stack.env"
# shellcheck disable=SC1091
source "$YND_TEMPLATE/scripts/library/oidc-gate.sh"

# True when the mesh template's registrar runs and its registration token exists.
ynd_gates_possible() {
    [ "$(docker container inspect -f '{{.State.Running}}' auth-registrar 2>/dev/null || true)" = true ] \
        && [ -n "$(_og_get OIDC_REGISTRATION_TOKEN "$OIDC_GATE_TOKEN_FILE")" ]
}

# ynd_register_gate <name> <state-env> — see oidc_gate_register for the return codes.
ynd_register_gate() {
    local name="$1" env="$2" form=dot root
    [ "$(mesh_env_get MESH_PRIMARY_FORM 2>/dev/null || true)" = dash ] && form=dash
    root="$(mesh_env_get DEFAULT_SERVICE_HOST 2>/dev/null || true)"
    oidc_gate_register "$env" "$(oidc_gate_prefix "$name")" "$name" \
        "$(oidc_gate_origins "$name" "$(ynd_routing_domains)" "$(ynd_mesh_domain)" "$form" "${root:-maison}")"
}

# Before a stack comes up: register its gate when the registrar is reachable, and
# copy the client into <compose-env> (the file compose reads) when that is not the
# state file itself. Never fails the caller; ensure-gate-clients.sh catches up.
ynd_register_gate_before_deploy() {
    local name="$1" env="$2" compose_env="${3:-}" key p
    OIDC_GATE_CHANGED=0
    ynd_gates_possible || return 0
    ynd_register_gate "$name" "$env" || return 0
    [ -n "$compose_env" ] && [ "$compose_env" != "$env" ] && [ -f "$compose_env" ] || return 0
    p="$(oidc_gate_prefix "$name")"
    for key in OIDC_CLIENT_ID OIDC_CLIENT_SECRET OIDC_PUBLIC_URL; do
        "$OIDC_GATE_ENV_MGR" set "${p}_$key" "$(_og_get "${p}_$key" "$env")" "$compose_env" >/dev/null
    done
}
