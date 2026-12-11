#!/bin/bash
# feature-provider-migration.sh - Let Yundera's migration orders run on their own, or not.
#
#   status | enable | disable
#
# enabled  = PROVIDER_MIGRATION=auto: a valid signed order from Yundera runs without
#            the owner (the default; library/provider-migration.sh holds the polarity)
# disabled = PROVIDER_MIGRATION=approve: orders are kept and shown in the admin app,
#            and nothing moves until the owner presses Start there
#
# Turning it off never cancels an order already received: one that has not started
# simply waits for the owner from then on.
#
# Prints {"id","enabled"} on stdout; errors on stderr with a non-zero exit.

set -euo pipefail

YND_ROOT="/DATA/AppData/yundera"
YND_TEMPLATE="$YND_ROOT/template"
PCS_ENV="$YND_ROOT/.pcs.env"
ENV_MGR="$YND_TEMPLATE/scripts/tools/env-file-manager.sh"

# shellcheck source=../library/provider-migration.sh disable=SC2034  # read by the library
PROVIDER_MIGRATION_PCS_ENV="$PCS_ENV"
# shellcheck disable=SC2034
PROVIDER_MIGRATION_ENV_MGR="$ENV_MGR"
source "$YND_TEMPLATE/scripts/library/provider-migration.sh"

emit() { printf '{"id":"provider-migration","enabled":%s}\n' "$1"; }

case "${1:-}" in
    status)
        if [ "$(provider_migration_mode)" = "auto" ]; then emit true; else emit false; fi
        ;;
    enable)
        "$ENV_MGR" set PROVIDER_MIGRATION auto "$PCS_ENV" >/dev/null
        emit true
        ;;
    disable)
        "$ENV_MGR" set PROVIDER_MIGRATION approve "$PCS_ENV" >/dev/null
        emit false
        ;;
    *)
        echo "Usage: $(basename "$0") status|enable|disable" >&2
        exit 1
        ;;
esac
