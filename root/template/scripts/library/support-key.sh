#!/bin/bash
# support-key.sh - the one reading of ENSURE_SUPPORT_KEY. Source it, don't run it.
#
# The Yundera support SSH key is OPT-IN: only true / 1 / yes / on (any case)
# authorizes it. Absent, empty or anything else = off. Every script that asks
# "should this box carry the support key?" calls support_key_opted_in, so the
# polarity lives here and nowhere else.
#
# Boxes provisioned before the key became opt-in had it on by default; the
# migration 2026-12-01-10-support-key-opt-in.sh wrote ENSURE_SUPPORT_KEY=true on
# those, so flipping the default did not take their support access away.

SUPPORT_KEY_PCS_ENV="${SUPPORT_KEY_PCS_ENV:-/DATA/AppData/yundera/.pcs.env}"
SUPPORT_KEY_ENV_MGR="${SUPPORT_KEY_ENV_MGR:-/DATA/AppData/yundera/template/scripts/tools/env-file-manager.sh}"

# Raw value of the flag ("" when absent or unreadable).
support_key_flag() {
    "$SUPPORT_KEY_ENV_MGR" get ENSURE_SUPPORT_KEY "$SUPPORT_KEY_PCS_ENV" 2>/dev/null || echo ""
}

# Exit 0 when the owner (or the orchestrator, at provisioning) opted in.
support_key_opted_in() {
    case "$(support_key_flag | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        true|1|yes|on) return 0 ;;
        *)             return 1 ;;
    esac
}
