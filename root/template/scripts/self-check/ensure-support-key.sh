#!/bin/bash

# Safety net for the Yundera support SSH key.
#
# After ensure-host-users.sh's first-run seed, the support key lives in
# admin@host's authorized_keys with nothing keeping it there — a user
# (or sshd reconfigure, or a key edit through the dashboard) can remove
# it and support access is silently gone. This script re-asserts the
# desired state every self-check tick.
#
# OPT-IN: ENSURE_SUPPORT_KEY in .pcs.env. "true" / "1" / "yes" / "on" =
# ensure. Absent, empty or anything else = skip (library/support-key.sh is
# the one reading of the flag). Boxes provisioned while the key was on by
# default were given ENSURE_SUPPORT_KEY=true by the migration
# 2026-12-01-10-support-key-opt-in.sh. Removal of the key on opt-out is
# done at toggle time by tools/feature-support-key.sh disable; this script
# never removes — it only adds.
#
# Source of truth for the public key is the orchestrator
# (${OPERATOR_API}/support/ssh-key). During steady-state self-checks a
# fetch failure is logged and we exit 0 — a one-cycle gap in the safety
# net beats blocking the rest of self-check. During first-boot
# provisioning (PCS_PROVISIONING=1) of a box that opted in, the same
# failures abort instead: the owner asked for support access, and
# clear-root-ssh-keys.sh / verify-handover-keys.sh would refuse the
# handover without it anyway — fail here, early, with the real reason.
# A box that did not opt in gets no key and is handed over with no
# operator SSH credential at all, by design. See fail() below.

set -euo pipefail

YND_ROOT="/DATA/AppData/yundera"

YND_TEMPLATE="$YND_ROOT/template"
PCS_ENV_FILE="$YND_ROOT/.pcs.env"
ENV_MANAGER="$YND_TEMPLATE/scripts/tools/env-file-manager.sh"
ADMIN_USER="admin"

# Failure handler. Outside provisioning, a transient miss is harmless —
# the next self-check tick retries — so keep the historical exit-0
# safety-net behaviour. During first-boot provisioning os-init.sh exports
# PCS_PROVISIONING=1, and fail() is only reached once the flag says the
# owner opted in: a box handed over without the key it asked for would be
# silently unreachable by support, so a failure to install it aborts
# provisioning.
fail() {
    echo "$1; skipping"
    if [ "${PCS_PROVISIONING:-0}" = "1" ]; then
        echo "PCS_PROVISIONING=1 and ENSURE_SUPPORT_KEY opted in — the support key must be installed before handover. Aborting."
        exit 1
    fi
    exit 0
}

# shellcheck source=../library/support-key.sh
SUPPORT_KEY_PCS_ENV="$PCS_ENV_FILE"
SUPPORT_KEY_ENV_MGR="$ENV_MANAGER"
source "$YND_TEMPLATE/scripts/library/support-key.sh"
if ! support_key_opted_in; then
    echo "ENSURE_SUPPORT_KEY='$(support_key_flag)' — support key not opted in, skipping"
    exit 0
fi

OPERATOR_API=$("$ENV_MANAGER" get OPERATOR_API "$PCS_ENV_FILE" 2>/dev/null || echo "")
if [ -z "$OPERATOR_API" ]; then
    OPERATOR_API="https://app.yundera.com/service/pcs"
fi
# URL construction mirrors SupportKey.ts in settings-center-app — keep
# them identical so the safety net and the dashboard hit the same
# endpoint and rotate together.
SUPPORT_URL="${OPERATOR_API%/}/support/ssh-key"

if ! id "$ADMIN_USER" >/dev/null 2>&1; then
    fail "User '$ADMIN_USER' not found — run ensure-host-users.sh first"
fi

ADMIN_HOME=$(getent passwd "$ADMIN_USER" | cut -d: -f6)
if [ -z "$ADMIN_HOME" ] || [ ! -d "$ADMIN_HOME" ]; then
    fail "Admin home dir missing"
fi
ADMIN_AK="$ADMIN_HOME/.ssh/authorized_keys"

# Fetch with a tight timeout — boot networking can be slow but blocking
# the rest of self-check on this is worse than missing one tick.
HTTP_RESPONSE=$(curl -sS --max-time 10 --retry 2 --retry-delay 2 \
    -w "HTTPSTATUS:%{http_code}" "$SUPPORT_URL" 2>/dev/null \
    || echo "HTTPSTATUS:000")
HTTP_CODE=$(echo "$HTTP_RESPONSE" | grep -o "HTTPSTATUS:[0-9]*" | cut -d: -f2)
HTTP_BODY=$(echo "$HTTP_RESPONSE" | sed -E 's/HTTPSTATUS:[0-9]*$//')

if [ "$HTTP_CODE" != "200" ]; then
    fail "Could not fetch support key from $SUPPORT_URL (HTTP $HTTP_CODE)"
fi

# Pull publicKey + fingerprint out of the JSON without a jq dep — same
# pattern ensure-yundera-user-data.sh uses.
SUPPORT_PUBKEY=$(echo "$HTTP_BODY" | grep -o '"publicKey":"[^"]*"' | head -n1 | sed 's/"publicKey":"\(.*\)"/\1/')
SUPPORT_FP=$(echo "$HTTP_BODY" | grep -o '"fingerprint":"[^"]*"' | head -n1 | sed 's/"fingerprint":"\(.*\)"/\1/')

if [ -z "$SUPPORT_PUBKEY" ] || [ -z "$SUPPORT_FP" ]; then
    fail "Malformed response from $SUPPORT_URL"
fi

mkdir -p "$ADMIN_HOME/.ssh"
chmod 700 "$ADMIN_HOME/.ssh"
touch "$ADMIN_AK"
chmod 600 "$ADMIN_AK"
chown -R "$ADMIN_USER:$ADMIN_USER" "$ADMIN_HOME/.ssh"

# Idempotency by fingerprint — substring match would re-add on key
# rotation and create duplicates / orphans.
PRESENT=0
if [ -s "$ADMIN_AK" ]; then
    while IFS= read -r FP; do
        if [ "$FP" = "$SUPPORT_FP" ]; then
            PRESENT=1
            break
        fi
    done < <(ssh-keygen -lf "$ADMIN_AK" 2>/dev/null | awk '{print $2}')
fi

if [ "$PRESENT" = "1" ]; then
    echo "✓ Support key present in $ADMIN_AK ($SUPPORT_FP)"
    exit 0
fi

printf '%s\n' "$SUPPORT_PUBKEY" >> "$ADMIN_AK"
chown "$ADMIN_USER:$ADMIN_USER" "$ADMIN_AK"
echo "→ Re-added Yundera support key to $ADMIN_AK ($SUPPORT_FP) — held in place by ENSURE_SUPPORT_KEY=true"
