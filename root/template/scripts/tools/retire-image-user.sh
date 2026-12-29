#!/bin/bash
# Retire the login account the provider's image came with, and give its UID to pcs.
#
# A cloud image ships a cloud-init default user (`debian` on Debian, `ubuntu` on
# Ubuntu) at UID 1000, with passwordless sudo. cloud-init installs the create-time
# SSH key on it as well as on root. Two things went wrong with that:
#
#   1. THE KEY STAYED. clear-root-ssh-keys.sh emptied root's file only, so the
#      control plane's bootstrap key kept a sudo login on every handed-over PCS,
#      opt-in support key or not.
#   2. THE NAME WAS WRONG. UID 1000 is what every app runs as (PUID=1000). With
#      the image's account on it, `pcs` got another UID and the owner's files
#      under /DATA were listed as belonging to `debian`.
#
# Called by ensure-host-users.sh, so at provisioning and on every self-check:
# boxes already handed over converge too. Every step checks its own state, and a
# run cut short is finished by the next one.
#
# Ubuntu boxes only lose the key: they are being phased out, their account stays.
#
# THE OWNER MAY HAVE ADOPTED THE ACCOUNT (a key of their own from the dashboard, a
# password, files, a crontab). Outside provisioning, only known bootstrap keys are
# removed, and an account with any sign of use is kept.

set -euo pipefail

TARGET_UID=1000
PCS_USER="pcs"

# Bootstrap keys control planes have installed, by fingerprint. Only needed for
# boxes handed over before this script existed: at provisioning
# (PCS_PROVISIONING=1) every key on the account is the bootstrap key.
BOOTSTRAP_FINGERPRINTS="
SHA256:obgj/ASEJc90IN/ntLTwIvlcgAcweR9mDIlFyjkIzb8
"

# Remove the bootstrap key(s) from one authorized_keys file, keeping the rest.
drop_bootstrap_keys() {
    local file="$1" tmp line fp dropped=0
    [ -s "$file" ] || return 0
    if [ "${PCS_PROVISIONING:-}" = "1" ]; then
        : > "$file"
        echo "→ Cleared the bootstrap key from $file"
        return 0
    fi
    tmp="$(mktemp "$file.XXXXXX")"
    while IFS= read -r line || [ -n "$line" ]; do
        fp="$(printf '%s\n' "$line" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')" || fp=""
        if [ -n "$fp" ] && grep -qxF -- "$fp" <<<"$BOOTSTRAP_FINGERPRINTS"; then
            dropped=$((dropped + 1))
            continue
        fi
        printf '%s\n' "$line" >> "$tmp"
    done < "$file"
    if [ "$dropped" -gt 0 ]; then
        chmod --reference="$file" "$tmp"
        chown --reference="$file" "$tmp"
        mv -f "$tmp" "$file"
        echo "→ Removed $dropped bootstrap key(s) from $file"
    else
        rm -f "$tmp"
    fi
}

# A process of this UID running on the host itself. Containers run their apps as
# UID 1000 all the time; they are told apart by their root directory.
has_host_process() {
    local uid="$1" root pid
    root="$(stat -Lc '%d:%i' /proc/1/root)"
    for pid in $(ps -eo uid=,pid= | awk -v u="$uid" '$1 == u {print $2}'); do
        [ "$(stat -Lc '%d:%i' "/proc/$pid/root" 2>/dev/null)" = "$root" ] && return 0
    done
    return 1
}

# Print why the account must be kept, or nothing when it is as the image left it.
sign_of_use() {
    local user="$1" home="$2" extra
    if grep -qsE '^[[:space:]]*[^#[:space:]]' "$home/.ssh/authorized_keys" "$home/.ssh/authorized_keys2"; then
        echo "it has an SSH key"
    elif [ "$(passwd -S "$user" | awk '{print $2}')" = "P" ]; then
        echo "it has a password"
    elif [ -s "/var/spool/cron/crontabs/$user" ]; then
        echo "it has a crontab"
    elif has_host_process "$(id -u "$user")"; then
        echo "it is logged in or running something"
    elif [ -d "$home" ]; then
        extra="$(find "$home" -mindepth 1 ! -type d \
            ! -path "$home/.bash_logout" ! -path "$home/.bashrc" ! -path "$home/.profile" \
            ! -path "$home/.bash_history" ! -path "$home/.sudo_as_admin_successful" \
            ! -path "$home/.cloud-locale-test.skip" ! -path "$home/.cache/motd.legal-displayed" \
            ! -path "$home/.ssh/authorized_keys" ! -path "$home/.ssh/authorized_keys2" -print -quit)"
        [ -z "$extra" ] || echo "its home has files ($extra)"
    fi
}

# --- 1. the image's account -------------------------------------------------

for user in debian ubuntu; do
    home="$(getent passwd "$user" | cut -d: -f6)" || home=""
    [ -n "$home" ] || continue
    for f in "$home/.ssh/authorized_keys" "$home/.ssh/authorized_keys2"; do
        drop_bootstrap_keys "$f"
    done

    [ "$user" = "debian" ] && [ "$(id -u "$user")" = "$TARGET_UID" ] && [ "$home" = "/home/$user" ] || continue
    reason="$(sign_of_use "$user" "$home")"
    if [ -n "$reason" ]; then
        echo "Keeping account '$user': $reason"
        continue
    fi

    userdel "$user"
    rm -rf "$home"
    # cloud-init's sudo rule. Left behind, it would apply to any later account of
    # that name. Only when it holds nothing else.
    sudoers="/etc/sudoers.d/90-cloud-init-users"
    if [ -f "$sudoers" ] && ! grep -vE '^[[:space:]]*(#|$)' "$sudoers" | grep -qvE "^$user[[:space:]]"; then
        rm -f "$sudoers"
    fi
    echo "→ Removed the image's account '$user'"
done

# --- 2. pcs on UID 1000 -----------------------------------------------------

id "$PCS_USER" >/dev/null 2>&1 || exit 0      # ensure-host-users.sh creates it there
if [ "$(id -g "$PCS_USER")" != "$TARGET_UID" ] && ! getent group "$TARGET_UID" >/dev/null; then
    groupmod -g "$TARGET_UID" "$PCS_USER"
fi
old_uid="$(id -u "$PCS_USER")"
if [ "$old_uid" != "$TARGET_UID" ] && ! getent passwd "$TARGET_UID" >/dev/null; then
    # The top of /DATA before the switch, while the old UID still tells what was
    # pcs's. Not deeper: an app's own files may use any UID, that one included.
    # ensure-host-users.sh re-owns the trees that are pcs's, right after this.
    for d in /DATA /DATA/* /home/"$PCS_USER"; do
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        chown --from="$old_uid" "$TARGET_UID:$TARGET_UID" "$d"
    done
    usermod -u "$TARGET_UID" "$PCS_USER"
    chown -R "$PCS_USER:$PCS_USER" "/home/$PCS_USER"
    echo "→ Moved '$PCS_USER' from UID $old_uid to $TARGET_UID"
fi
