#!/bin/bash
# Verify the SSH-key posture at the end of PCS handover.
#
# Expected end state once a PCS is handed over to its user:
#   - /home/admin/.ssh/authorized_keys  — when ENSURE_SUPPORT_KEY opted in:
#     non-empty, holds the support key installed by ensure-support-key.sh
#     (API-sourced), the orchestrator's only way back in after handover.
#     When not opted in (the default): not checked — no operator key is
#     the intended posture.
#   - every other account's authorized_keys — empty/absent, root's and the
#     image's default user's included: the create-time bootstrap ("perso") key
#     has been cleared by clear-root-ssh-keys.sh.
#
# This is a final gate, not a fixer: ensure-support-key.sh installs
# the support key during the self-check pass, and clear-root-ssh-keys.sh
# (run by os-init.sh just before this) drops the bootstrap key. If either
# invariant is violated here, something went wrong upstream — fail loud so
# provisioning aborts (os-init.sh runs this under `set -e`) rather than
# shipping a PCS that is either unreachable (no support key) or still
# trusts the bootstrap key (perso key left on an account).
#
# Note: the support key is OPT-IN (library/support-key.sh). The orchestrator
# stages .pcs.env, so it is what writes ENSURE_SUPPORT_KEY=true when the
# owner asked for support access at signup; such a box must not pass
# handover without the key.

set -e

if [ -f /.dockerenv ]; then
    echo "→ Inside Docker - dev environment detected. Skipping setup."
    exit 0
fi

ADMIN_KEYS="/home/admin/.ssh/authorized_keys"
failed=0

# shellcheck source=../library/support-key.sh
source "$(dirname "$0")/../library/support-key.sh"
if ! support_key_opted_in; then
    echo "✓ support key not opted in — admin carries no operator key (by design)"
elif [ -s "$ADMIN_KEYS" ]; then
    echo "✓ $ADMIN_KEYS present and non-empty (support key installed)"
else
    echo "✗ $ADMIN_KEYS missing or empty — support key opted in but not installed, PCS would be unreachable"
    failed=1
fi

leftover=0
while IFS=: read -r name _ _ _ _ home _; do
    [ "$name" != "admin" ] || continue
    for f in "$home/.ssh/authorized_keys" "$home/.ssh/authorized_keys2"; do
        if [ -s "$f" ]; then
            echo "✗ $f is non-empty — bootstrap (perso) key not cleared"
            leftover=1
            failed=1
        fi
    done
done < <(getent passwd)
[ "$leftover" -ne 0 ] || echo "✓ no key outside admin — bootstrap key cleared"

if [ "$failed" -ne 0 ]; then
    echo "✗ Handover SSH-key verification FAILED."
    exit 1
fi

echo "✓ Handover SSH-key posture verified."
