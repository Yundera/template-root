#!/bin/bash
# provider-migration.sh - the one reading of PROVIDER_MIGRATION. Source it, don't run it.
#
# Yundera may ask this box to move to another machine (a plan change, a host
# retirement, an OS phase-out) with a signed migration order
# (pcs-orchestrator doc/provider-migration.md). The box runs the move itself, with
# its own migration key; Yundera never logs in. This flag says what the box does
# with a valid order:
#
#   auto     (default) run it: at once when the owner asked for it, otherwise in
#            the nightly self-check once its notice has passed
#   approve  keep it and show it in the admin app; nothing runs until the owner
#            presses Start there
#
# OPT-OUT: absent, empty or anything but "approve" = auto. Every script that asks
# "may an order run without the owner?" calls provider_migration_mode, so the
# polarity lives here and nowhere else.

PROVIDER_MIGRATION_PCS_ENV="${PROVIDER_MIGRATION_PCS_ENV:-/DATA/AppData/yundera/.pcs.env}"
PROVIDER_MIGRATION_ENV_MGR="${PROVIDER_MIGRATION_ENV_MGR:-/DATA/AppData/yundera/template/scripts/tools/env-file-manager.sh}"

# Raw value of the flag ("" when absent or unreadable).
provider_migration_flag() {
    "$PROVIDER_MIGRATION_ENV_MGR" get PROVIDER_MIGRATION "$PROVIDER_MIGRATION_PCS_ENV" 2>/dev/null || echo ""
}

# Prints "auto" or "approve".
provider_migration_mode() {
    case "$(provider_migration_flag | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        approve) echo approve ;;
        *)       echo auto ;;
    esac
}
