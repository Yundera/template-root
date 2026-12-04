#!/bin/bash
# Migration: no on-link subnet route on Contabo boxes
#
# Contabo gives a VM its address with the subnet's prefix (/17, /21, /23...),
# so the kernel adds an on-link route for the whole subnet and sends traffic to
# any address in it straight onto the segment. Contabo isolates its customers
# there: only the gateway answers ARP. Another Contabo server in the same subnet
# is unreachable both ways: its packets arrive, the replies are lost. Reported
# 2026-12-03 by an owner with a second Contabo VPS in the PCS's /17. A stock
# Contabo VPS has the same route; the 2026-11-23 rewrite copied it unchanged.
#
# The fix is the one contabo-middleware applies on every claim
# (`src/provisioner/hostBaseline.ts`, which has the reasoning): each IPv4
# address moves into its own [Address] section with `AddPrefixRoute=no`. The
# address keeps its prefix; everything goes through the gateway, which an
# on-link default route reaches without a subnet route. Keep this rewrite and
# the middleware's in step. The 2026-11-23 migration is left as shipped: on a
# box it has just converted, this one runs right after it, with the safeguards
# below.
#
# Which boxes: only those whose /etc/systemd/network/10-netplan-<iface>.network
# is the Contabo host baseline (our header), without `AddPrefixRoute=` yet. A
# box claimed by the middleware since this change has the new shape already.
# Every other box is left alone and its network is never re-applied.
#
# Switching live is the dangerous part. Measured on holyhorse 2026-12-04: the
# running default route had no `onlink` flag, although the 2026-11-23 unit asks
# for one (networkd keeps an existing identical route and never re-adds it), so
# it only worked through the subnet route. Removing that route with
# `networkctl reload` cut the box off, `reconfigure` did not bring it back, and
# only a reboot from the Contabo panel did. After the reboot the same unit
# passed 51 of 51 reload / reconfigure / restart. So, in order:
#   1. Skip unless the box is online now: nothing else would prove the switch.
#   2. Make the running default route on-link (`ip route replace`). Harmless:
#      the gateway is on the link either way. Undo it and stop if the box goes
#      offline.
#   3. Arm a rescue: a transient timer that, 10 minutes later, puts the
#      previous unit back, marks this migration rolled back and reboots. A box
#      the switch cuts off comes back on its old network, at worst one reboot
#      later, inside the self-check window.
#   4. Write the unit, reload (reconfigure if needed), and check the box is
#      online with no subnet route.
#   5. Online: cancel the rescue. Offline: roll back live (previous unit,
#      reload, the subnet and default routes put back by hand); cancel the
#      rescue only if that brings the box back, otherwise let it reboot.
# A box rolled back once is never retried: the marker says so, and the log has
# the reason. Never fails the sync.

set -euo pipefail

MIGRATION_NAME="$(basename "$0")"
MARKER_DIR="/DATA/AppData/yundera/migration-markers"
ROLLED_BACK="$MARKER_DIR/$(basename "$0" .sh).rolled-back"
RESCUE="yundera-net-rescue"

echo "Starting migration: $MIGRATION_NAME"

if [ -f /.dockerenv ]; then
    echo "Inside Docker - dev environment detected. Skipping."
    exit 0
fi
if [ -f "$ROLLED_BACK" ]; then
    echo "Rolled back on this box before ($(cat "$ROLLED_BACK")) - not retrying"
    exit 0
fi

IFACE=$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
GW=$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i + 1); exit}}')
if [ -z "$IFACE" ] || [ -z "$GW" ]; then
    echo "No IPv4 default route via a gateway - nothing to do"
    exit 0
fi
UNIT="/etc/systemd/network/10-netplan-$IFACE.network"
OLD="$UNIT.2026-12-04.old"

if [ ! -f "$UNIT" ] || ! grep -q '^# Contabo host baseline' <<< "$(head -1 "$UNIT")"; then
    echo "No Contabo host baseline unit for $IFACE - nothing to do"
    exit 0
fi
if grep -q '^AddPrefixRoute=' "$UNIT" || grep -q '^\[Address\]' "$UNIT"; then
    echo "$UNIT already has its address section - nothing to do"
    exit 0
fi
if ! grep -q '^GatewayOnLink=yes$' "$UNIT"; then
    echo "Warning: $UNIT has no on-link gateway - left it alone"
    exit 0
fi

awk '
NR == 1 { print; print "# Subnet route off by template-root migration 2026-12-04."; next }
/^\[/ { sec = $0 }
sec == "[Network]" && /^Address=[0-9.]+\// { addr[++n] = $0; next }
{ print }
END { for (i = 1; i <= n; i++) { print ""; print "[Address]"; print addr[i]; print "AddPrefixRoute=no" } }
' "$UNIT" > "$UNIT.tmp"
if [ "$(grep -c '^Address=' "$UNIT.tmp")" != "$(grep -c '^Address=' "$UNIT")" ] \
    || [ "$(grep -c '^AddPrefixRoute=no$' "$UNIT.tmp")" = 0 ]; then
    rm -f "$UNIT.tmp"
    echo "Warning: unexpected result rewriting $UNIT - left it alone"
    exit 0
fi

state() { networkctl list "$IFACE" --no-pager --no-legend 2>/dev/null | awk '{print $5}'; }
settle() { sleep 2; for _ in $(seq 1 30); do case "$(state)" in configured|failed) return;; esac; sleep 1; done; }
subnet() { ip -4 route show dev "$IFACE" proto kernel scope link 2>/dev/null; }
online() {
    for _ in 1 2 3 4 5; do
        ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 && return 0
        ping -c1 -W2 8.8.8.8 >/dev/null 2>&1 && return 0
        sleep 2
    done
    return 1
}
default_onlink() { ip route replace default via "$GW" dev "$IFACE" proto static onlink; }

# 1. Only a box we can see online can prove the switch.
if ! online; then
    rm -f "$UNIT.tmp"
    echo "Warning: no connectivity before the switch - left $UNIT alone"
    exit 0
fi
SUBNET_ROUTE=$(subnet | head -1)

# 2. On-link default route first, so the subnet route is not what reaches the gateway.
DEFAULT_BEFORE=$(ip -4 route show default | head -1)
default_onlink
if ! online; then
    # shellcheck disable=SC2086 # the saved route is a list of ip-route words
    ip route replace $DEFAULT_BEFORE || true
    rm -f "$UNIT.tmp"
    echo "Warning: offline with an on-link default route - restored [$DEFAULT_BEFORE], left $UNIT alone"
    exit 0
fi

# 3. Rescue: previous unit back, marked rolled back, reboot, unless cancelled.
cp -p "$UNIT" "$OLD"
mkdir -p "$MARKER_DIR"
systemctl stop "$RESCUE.timer" >/dev/null 2>&1 || true
systemctl reset-failed "$RESCUE.service" >/dev/null 2>&1 || true
if ! systemd-run --quiet --unit="$RESCUE" --on-active=10min /bin/sh -c \
    "cp -p '$OLD' '$UNIT'; echo 'no connectivity after the switch, rescue reboot $(date -u +%Y-%m-%dT%H:%M:%SZ)' > '$ROLLED_BACK'; systemctl reboot"; then
    rm -f "$UNIT.tmp"
    echo "Warning: could not arm the rescue timer - left $UNIT alone"
    exit 0
fi

# 4. Switch.
mv "$UNIT.tmp" "$UNIT"
echo "Wrote $UNIT (previous copy: $OLD), rescue armed"
networkctl reload
settle
if [ "$(state)" != configured ] || [ -n "$(subnet)" ]; then
    echo "$IFACE is $(state) after reload, subnet route: [$(subnet | head -1)] - reconfiguring"
    networkctl reconfigure "$IFACE"
    settle
fi
grep -q onlink <<< "$(ip -4 route show default)" || default_onlink

# 5. Keep it, or roll back.
if online; then
    systemctl stop "$RESCUE.timer" >/dev/null 2>&1 || true
    if [ -n "$(subnet)" ]; then
        echo "Warning: online, but the subnet route is still on $IFACE ($(subnet | head -1)) - a reboot drops it"
    else
        echo "$IFACE $(state), online, no subnet route"
    fi
else
    echo "Warning: offline after the switch ($IFACE $(state)) - rolling back"
    cp -p "$OLD" "$UNIT"
    networkctl reload
    settle
    # shellcheck disable=SC2086 # the saved route is a list of ip-route words
    [ -n "$(subnet)" ] || [ -z "$SUBNET_ROUTE" ] || ip route replace $SUBNET_ROUTE dev "$IFACE" || true
    default_onlink || true
    if online; then
        systemctl stop "$RESCUE.timer" >/dev/null 2>&1 || true
        echo "offline after the switch, rolled back live $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$ROLLED_BACK"
        echo "Warning: rolled back to the previous unit, online again - not retrying on this box"
    else
        echo "Warning: still offline after the rollback - the rescue timer reboots the box on the previous unit"
    fi
fi
echo "Migration $MIGRATION_NAME completed successfully"
