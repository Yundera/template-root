#!/bin/bash
# feature-support-key.sh - Turn the Yundera support SSH key on or off.
#
#   status | enable | disable
#
# The key lets Yundera SSH in to help when something inside the PCS breaks.
# It is OPT-IN: ENSURE_SUPPORT_KEY=true in .pcs.env authorizes it, and
# ensure-support-key.sh then re-asserts it on every self-check tick. Absent or
# anything else = off (library/support-key.sh holds the polarity).
#
# DISABLE DOES TWO THINGS, and that is the reason this script exists rather than
# a bare `env-file-manager.sh set`. ensure-support-key.sh only ever ADDS — it has
# no removal path, so a failed fetch can never lock support out. Writing the flag
# therefore stops the key coming back but leaves the one on disk in place. Off
# has to mean gone, so this removes it too.
#
# Prints {"id","enabled"} on stdout; errors on stderr with a non-zero exit.

set -euo pipefail

YND_ROOT="/DATA/AppData/yundera"

YND_TEMPLATE="$YND_ROOT/template"
PCS_ENV="$YND_ROOT/.pcs.env"
ENV_MGR="$YND_TEMPLATE/scripts/tools/env-file-manager.sh"
ENSURE="$YND_TEMPLATE/scripts/self-check/ensure-support-key.sh"
ADMIN_USER="admin"
FLAG="ENSURE_SUPPORT_KEY"

error() { echo "ERROR: $1" >&2; exit 1; }

env_get() { "$ENV_MGR" get "$1" "$PCS_ENV" 2>/dev/null || echo ""; }

# shellcheck source=../library/support-key.sh
SUPPORT_KEY_PCS_ENV="$PCS_ENV"
SUPPORT_KEY_ENV_MGR="$ENV_MGR"
source "$YND_TEMPLATE/scripts/library/support-key.sh"

enabled() {
    if support_key_opted_in; then echo true; else echo false; fi
}

emit() { printf '{"id":"support-key","enabled":%s}\n' "$1"; }

# Remove by FINGERPRINT, not substring: the key rotates, and a text match would
# leave the old one behind. Fingerprint each line separately — `ssh-keygen -lf`
# over the whole file skips blanks and comments, so its Nth output line is not
# the Nth file line.
remove_key() {
    local api url pubkey fp home ak tmp line lfp

    api="$(env_get OPERATOR_API)"
    [ -n "$api" ] || api="https://app.yundera.com/service/pcs"
    url="${api%/}/support/ssh-key"

    home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)" || error "user '$ADMIN_USER' not found"
    ak="$home/.ssh/authorized_keys"
    [ -s "$ak" ] || return 0

    pubkey="$(curl -sS --max-time 10 "$url" 2>/dev/null | grep -o '"publicKey":"[^"]*"' | head -n1 | sed 's/"publicKey":"\(.*\)"/\1/')" \
        || error "could not reach $url; the flag is set but the key is still authorized"
    [ -n "$pubkey" ] || error "no key in the response from $url; the flag is set but the key is still authorized"
    fp="$(printf '%s\n' "$pubkey" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')"
    [ -n "$fp" ] || error "could not fingerprint the support key"

    tmp="$(mktemp)"
    while IFS= read -r line || [ -n "$line" ]; do
        lfp="$(printf '%s\n' "$line" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')"
        [ "$lfp" = "$fp" ] && continue
        printf '%s\n' "$line" >> "$tmp"
    done < "$ak"

    # Write INTO the file, don't `mv` over it: mktemp gives 0600 root, and sshd
    # refuses an authorized_keys with the wrong ownership.
    cat "$tmp" > "$ak"
    rm -f "$tmp"
    chmod 600 "$ak"
    chown "$ADMIN_USER:$ADMIN_USER" "$ak" 2>/dev/null || true
}

case "${1:-}" in
    status)
        emit "$(enabled)"
        ;;
    enable)
        "$ENV_MGR" set "$FLAG" true "$PCS_ENV" >/dev/null
        "$ENSURE" >/dev/null || error "flag set, but ensure-support-key.sh failed"
        emit true
        ;;
    disable)
        "$ENV_MGR" set "$FLAG" false "$PCS_ENV" >/dev/null
        remove_key
        emit false
        ;;
    *)
        echo "Usage: $(basename "$0") status|enable|disable" >&2
        exit 1
        ;;
esac
