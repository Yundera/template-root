#!/bin/bash
# Clear the bootstrap SSH key from every account — one-shot at handover.
#
# The host provider creates the machine with the orchestrator's bootstrap
# ("perso") key in /root/.ssh/authorized_keys (contabo-middleware creates the
# VPS with it on root), and the orchestrator SSHes in as root over that
# claim-time connection to run pcs-init.sh. Once the PCS is handed over, orchestrator access —
# if the owner opted in to it (ENSURE_SUPPORT_KEY=true) — goes through the
# `admin` sudoer's API-sourced support key (ensure-support-key.sh), so
# root's bootstrap key is no longer needed and is dropped here.
#
# Not only root's: cloud-init installs the same key on the image's default user
# (`debian`, `ubuntu`), a passwordless sudoer. Until 2026-12-29 that copy stayed.
# At this point no owner has touched the box, so every key outside `admin` is the
# bootstrap key.
#
# Deliberately a one-shot invoked from os-init.sh, NOT a recurring
# self-check: after handover the box belongs to the user, who is free to
# add their own root key — a recurring "keep /root clear" invariant would
# wipe it on the next tick.

set -e

if [ -f /.dockerenv ]; then
    echo "Inside Docker - dev environment detected. Skipping setup."
    exit 0
fi

ADMIN_KEYS="/home/admin/.ssh/authorized_keys"

# Precondition: the replacement credential must already exist.
#
# This is the only irreversible step in provisioning — everything else can be
# retried. ensure-support-key.sh already aborts the self-check when it cannot
# install the support key, but that only protects the host if the failure
# propagates all the way up through self-check.sh → self-check-reboot.sh →
# execute_script_with_logging → os-init.sh's `set -e`. On 2026-08-23 that chain
# broke (lock contention returned exit 0, which os-init.sh read as success) and
# this script wiped root's key on a host where `admin` had never been created.
# The result was a host with no root key, no support key, and password auth
# already disabled by ensure-ssh.sh — unreachable, unrecoverable.
#
# Checking the precondition here is invariant to that entire chain.
#
# The support key is OPT-IN (library/support-key.sh). The precondition only
# applies to a box that opted in: one that did not is MEANT to be handed over
# with no operator SSH credential, and keeping the bootstrap key on root to
# avoid that would hand the operator root on a box whose owner said no. The
# admin user must still exist either way — a box without it is a broken
# self-check, not an opt-out.
if ! id admin >/dev/null 2>&1; then
    echo "✗ user 'admin' does not exist — refusing to clear root's bootstrap key."
    echo "  ensure-host-users.sh must succeed first."
    exit 1
fi

# shellcheck source=../library/support-key.sh
source "$(dirname "$0")/../library/support-key.sh"
if support_key_opted_in; then
    if [ ! -s "$ADMIN_KEYS" ]; then
        echo "✗ $ADMIN_KEYS missing or empty — refusing to clear root's bootstrap key."
        echo "  ENSURE_SUPPORT_KEY opted in, but the support key is not installed:"
        echo "  dropping root's key now would leave this host with no way in at all."
        echo "  ensure-host-users.sh and ensure-support-key.sh must succeed first."
        exit 1
    fi
    after="orchestrator now uses the admin support key"
else
    after="support key not opted in, no operator SSH access remains"
fi

while IFS=: read -r name _ _ _ _ home _; do
    [ "$name" != "admin" ] || continue
    for f in "$home/.ssh/authorized_keys" "$home/.ssh/authorized_keys2"; do
        if [ -s "$f" ]; then
            : > "$f"
            echo "Cleared $f - bootstrap key dropped; $after"
        fi
    done
done < <(getent passwd)
