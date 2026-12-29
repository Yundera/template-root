#!/bin/bash
# New PCS only: remove the login account the provider's image came with, and give
# its UID to pcs.
#
# A cloud image ships a cloud-init default user (`debian`, `ubuntu`) at UID 1000,
# with passwordless sudo, and cloud-init installs the create-time SSH key on it as
# well as on root. Left in place, the control plane's bootstrap key keeps a sudo
# login after handover, and the owner's files (every app runs as PUID=1000) are
# listed as belonging to `debian` while `pcs` gets another UID.
#
# Called by ensure-host-users.sh on a box's first setup only: a create
# (PCS_PROVISIONING=1), or a migration target (no `pcs` account yet). NEVER on a
# box already in use: its owner may log in with that account, and removes the key
# from the dashboard if they want to.

set -euo pipefail

TARGET_UID=1000
PCS_USER="pcs"

if [ "${PCS_PROVISIONING:-}" != "1" ] && id "$PCS_USER" >/dev/null 2>&1; then
    echo "Not a new PCS - host accounts left as they are"
    exit 0
fi

# --- 1. the image's account -------------------------------------------------

user="$(getent passwd "$TARGET_UID" | cut -d: -f1)" || user=""
case "$user" in
    debian|ubuntu)
        # The key first: it must go even if the account cannot.
        rm -f "/home/$user/.ssh/authorized_keys" "/home/$user/.ssh/authorized_keys2"
        userdel "$user"
        rm -rf "/home/$user"
        # cloud-init's sudo rule for it. Left behind, it would apply to any later
        # account of that name.
        rm -f /etc/sudoers.d/90-cloud-init-users
        echo "→ Removed the image's account '$user'"
        ;;
esac

# --- 2. pcs on UID 1000 -----------------------------------------------------

# pcs-init.sh creates pcs before this runs, on the next free UID. When there is no
# pcs yet, ensure-host-users.sh creates it on 1000 right after this.
old_uid="$(id -u "$PCS_USER" 2>/dev/null)" || exit 0
if [ "$old_uid" != "$TARGET_UID" ] && ! getent passwd "$TARGET_UID" >/dev/null; then
    groupmod -g "$TARGET_UID" "$PCS_USER"
    usermod -u "$TARGET_UID" "$PCS_USER"
    # Nothing but the template is under /DATA yet, and all of it is pcs's.
    chown -R --from="$old_uid" "$PCS_USER:$PCS_USER" /DATA
    # No --from here: usermod has already changed the home's owner, not its group.
    chown -R "$PCS_USER:$PCS_USER" "/home/$PCS_USER"
    echo "→ Moved '$PCS_USER' from UID $old_uid to $TARGET_UID"
fi
