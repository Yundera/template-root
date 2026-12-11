#!/bin/bash
# ensure-migration-order.sh - start a Yundera migration order whose notice has passed.
#
# An order Yundera initiated (a host retirement, an OS phase-out) carries a
# notice: it must not run before `notBefore`, and the move then happens in the
# nightly self-check, the window owners expect disruption in. This step starts
# it when the box is in auto mode (PROVIDER_MIGRATION, library/provider-migration.sh).
# In approve mode it only reports that the order waits for the owner.
#
# LAST IN scripts-config.txt: the run it starts holds this template's self-check
# lock (MIGRATE_HOLD_LOCKS) for the whole move, so it waits for this self-check
# to end - immediately, since nothing comes after.
#
# Never fails the self-check: a refused or failed start is logged, and the order
# stays for the owner and the orchestrator to see.

TOOL="/DATA/AppData/yundera/template/scripts/tools/migration-order.sh"

if [ ! -s /DATA/AppData/yundera/migration/order.json ]; then
    echo "No migration order"
    exit 0
fi

bash "$TOOL" run-due || echo "WARNING: the migration order could not be started (exit $?)"
exit 0
