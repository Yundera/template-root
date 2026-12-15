#!/bin/bash
# ensure-maison-onboarding.sh - Keep Maison's dashboard free of a forced onboarding redirect.
#
# ONBOARDING IS DEFERRED, NOT FORCED (since 2026-12-15). From 2026-10-16 this script handed
# Maison a managed `onboarding` setting
#
#   {"check_url":"http://admin-app/api/onboarding/check","token":"${secret:onboarding_token}"}
#
# and Maison redirected (303) every navigation to the admin app's slides while the admin
# app answered show:true — and before that (Maison <= 1.1.62) a `{"url":…}` setting or
# /DATA/AppData/maison/onboarding.json did the same. An owner who skipped the backup slide
# had no backups at all. Now nothing waits on the owner:
#   - backups: ensure-backup-config.sh mints the initial repository password on empty
#     storage, Maison mails it (escrow) and keeps a notification open until the owner
#     changes it;
#   - the local account: the mesh template raises a Maison notification whose button opens
#     ACCOUNT_SETUP_URL (written by library/mesh.sh mesh_write_contract).
#
# So this script now RELEASES the setting every run (a no-op when nothing manages it) and
# removes the legacy file, which converges every box that still carries either. Maison
# without a managed `onboarding` setting shows the dashboard directly.
#
# ONBOARDING_CHECK_TOKEN is still minted (idempotent): the admin-app container is handed
# it, and its /api/onboarding/check route stays guarded while it exists.
#
# ORDERING: after ensure-mesh-installed.sh (the maison folder is the mesh template's, and
# the token is minted there).

set -euo pipefail

YND_ROOT="/DATA/AppData/yundera"
YND_TEMPLATE="$YND_ROOT/template"
source "$YND_TEMPLATE/scripts/library/log.sh"
# ensure_secret: reads ONBOARDING_CHECK_TOKEN (minted by ensure-mesh-installed.sh).
source "$YND_TEMPLATE/scripts/library/secrets.sh"

MAISON_DIR="/DATA/AppData/maison"
ONBOARDING_FILE="$MAISON_DIR/onboarding.json"

# Idempotent: returns the value ensure-mesh-installed.sh minted, or mints it if that
# script has not run yet on this box. Never fatal.
ONBOARDING_CHECK_TOKEN=""
ensure_secret ONBOARDING_CHECK_TOKEN openssl rand -hex 32 >/dev/null 2>&1 || ONBOARDING_CHECK_TOKEN=""

if [ ! -d "$MAISON_DIR" ]; then
    log_info "$MAISON_DIR does not exist yet (the mesh template deploys it); no onboarding redirect to release"
    exit 0
fi

# The legacy gate file (Maison <= 1.1.62 reads it while no setting is managed): removed
# whatever else happens, so no CLI-less Maison keeps redirecting.
rm -f "$ONBOARDING_FILE"

# A Maison image with the `maison` CLI takes managed settings; one older than that only
# reads the file, already gone. The dashboard not running right now looks the same: the
# next run releases the setting.
if ! docker exec maison-app maison help >/dev/null 2>&1; then
    log_info "Maison CLI not reachable; legacy onboarding gate file removed"
    exit 0
fi

if ! out="$(docker exec maison-app maison settings release onboarding 2>&1 >/dev/null)"; then
    log_error "Maison refused to release the onboarding setting: $out"
    exit 1
fi
log_info "Maison has no onboarding redirect (owner setup is offered through notifications)"
