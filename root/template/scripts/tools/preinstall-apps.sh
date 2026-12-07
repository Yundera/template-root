#!/bin/bash
# preinstall-apps.sh — install the apps this PCS ships with, once, at provisioning.
#
# Reads PREINSTALL_APPS (staged by the orchestrator into .pcs.env) and asks Maison
# to install each one with `maison apps install` — the same handler the
# dashboard's Install button calls, reached over Maison's admin socket.
#
# The result is an app indistinguishable from one the user installed by hand:
# Maison writes /DATA/AppData/<app>/ with the store's docker-compose.yml byte for
# byte, the seed tree, the icon, a prefilled .env, and the x-compose-app update
# reference — so backup, restore, update and uninstall all work on it afterwards.
# Nothing here writes app files itself.
#
# WHY THE ADMIN SOCKET AND NOT HTTP. This script used to POST to maison-app:8080/api
# directly. Since the mesh template hands Maison IDENTITY_ASSERTION_SECRET, every
# /api request without the AppShield gate's signed X-AppShield-Assertion gets a 401
# — a host script cannot mint one, and must not hold the gate's key to try. The
# readiness probe read that 401 as "not up yet", waited out its 120 s and skipped
# every app, on every new box (2026-12-07: maison 1.1.135 to 1.1.147). The admin
# socket (`docker exec maison-app maison …`) is the deployment's documented way in,
# never asks for the assertion, and is reachable only by root on the host. It needs
# a Maison that knows `apps install`; an older one says so in the log.
#
# ONE-SHOT, NOT A SELF-CHECK. It is invoked from os-init.sh, which runs exactly
# once per VM lifecycle, alongside clear-root-ssh-keys.sh and lock-password-auth.sh.
# That is the whole guard — no marker file is needed, and none should be added.
# A recurring "ensure these apps exist" check would reinstall, every night, an app
# the user had deliberately uninstalled. "Preinstalled" means the box shipped with
# it, not that the box must always have it.
#
# ORDERING: must run AFTER self-check-reboot.sh has completed inside os-init.sh —
# the mesh template's install (ensure-mesh-installed.sh) is what brings Maison up, and there is nothing to install
# into before it has. Placed at the very end of os-init.sh, after the SSH-key
# handover block: this is the least critical step on the box and the only one that
# touches the network, and it has no business delaying an irreversible handover.
#
# NEVER FAILS THE PROVISION. os-init.sh runs under `set -e`, so a non-zero exit
# here would abort a PCS create over a missing dashboard tile. Every failure is
# logged and this script still exits 0.

set -uo pipefail

YND_ROOT="/DATA/AppData/yundera"

YND_TEMPLATE="$YND_ROOT/template"
source "$YND_TEMPLATE/scripts/library/log.sh"

if [ -f /.dockerenv ]; then
    log "Inside Docker - dev environment detected. Skipping preinstall."
    exit 0
fi

ENV_MANAGER="$YND_TEMPLATE/scripts/tools/env-file-manager.sh"

# Maison's own container (the dashboard process and its admin socket). NOT the
# `maison` container in front of it, which is the AppShield gate.
MAISON_CONTAINER="maison-app"

# How long to wait for Maison to answer at all. It is already up by the time
# os-init.sh reaches this point — the self-check brought the stack up several
# scripts ago — so this is a formality. Each `maison` call also waits up to 30 s
# for the socket by itself.
READY_TIMEOUT=120

# How long to keep reporting install progress before returning. Purely for
# visibility in the orchestrator's create log: Maison installs on a background
# context of its own, so hitting this deadline means "still going", not "failed",
# and the app finishes either way.
SETTLE_TIMEOUT=180

# From the source file: the yundera .env only carries what its compose file reads.
PREINSTALL_APPS="$("$ENV_MANAGER" get PREINSTALL_APPS "$YND_ROOT/.pcs.env")"

if [ -z "$PREINSTALL_APPS" ]; then
    log "PREINSTALL_APPS is empty - nothing to preinstall"
    exit 0
fi

log "Preinstalling apps: $PREINSTALL_APPS"

# maison <args…> — the maison CLI inside Maison's container. Its stdout is the
# server's JSON answer; on failure it exits non-zero with the reason on stderr.
maison() {
    docker exec "$MAISON_CONTAINER" maison "$@"
}

log "Waiting for Maison on $MAISON_CONTAINER (up to ${READY_TIMEOUT}s)..."
ready=0
started=$(date +%s)
last_err=""
while [ $(( $(date +%s) - started )) -lt "$READY_TIMEOUT" ]; do
    if last_err="$(maison apps list 2>&1 >/dev/null)"; then
        ready=1
        break
    fi
    # A Maison that does not know the command will not learn it by waiting.
    case "$last_err" in
        *"invalid command"*) break ;;
    esac
    sleep 5
done
waited=$(( $(date +%s) - started ))

if [ "$ready" -ne 1 ]; then
    case "$last_err" in
        *"invalid command"*)
            log_error "This Maison image has no 'maison apps' command (needs a newer Maison)" ;;
        *)
            log_error "Maison did not answer after ${waited}s: ${last_err:-no output}" ;;
    esac
    log_error "Skipping preinstall of: $PREINSTALL_APPS"
    exit 0
fi
log "Maison is ready (after ${waited}s)"

# Each PREINSTALL_APPS entry is a store reference in Maison's own grammar, the same
# string the dashboard puts in a store deep link, so a locator can be copied straight
# out of the store panel's address bar:
#
#   Guide                                                  merged catalog (the box's
#                                                          configured stores)
#   Apps/Guide                                             ditto, explicit folder
#   github.com/Yundera/AppStore/archive/refs/heads/main.zip/-/Apps/Guide
#                                                          that store, pinned
#
# Maison parses it (`maison apps install` passes it to appstore.ParseRef). A locator
# is worth preferring for anything that matters: it is fetched on demand rather than
# read from the merged catalog — which Maison refreshes asynchronously at startup, so
# a bare id can lose a race with its own boot and 404 — and it is recorded as the
# app's update reference.

installed=""
requested=0
accepted=0

IFS=',' read -ra REFS <<< "$PREINSTALL_APPS"
for raw_ref in "${REFS[@]}"; do
    ref="$(echo "$raw_ref" | xargs)"   # trim surrounding whitespace
    [ -z "$ref" ] && continue
    requested=$((requested + 1))

    # Returns as soon as Maison has accepted the install, which then runs detached.
    if ! body="$(maison apps install "$ref" 2>&1)"; then
        log_error "[$requested] FAILED to install '$ref': $body"
        continue
    fi

    # Maison answers with the resolved compose project name, which is the app's
    # tile id and need not match the store id (the compose file's own `name:` wins).
    # Take it from the response rather than guessing it.
    project="$(echo "$body" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')"
    [ -z "$project" ] && project="${ref##*/}"

    accepted=$((accepted + 1))
    installed="$installed $project"
    log "[$requested] Accepted: $ref -> $project"
done

log "Requested $requested app(s), $accepted accepted by Maison"

if [ -z "$installed" ]; then
    exit 0
fi

# Report progress until every accepted install settles, or the deadline passes.
#
# Nothing here can fail the provision: a tile still installing at the deadline goes
# on installing inside Maison, and a tile that errored keeps its install_error on
# the dashboard for the user (and support) to see.
log "Waiting up to ${SETTLE_TIMEOUT}s for installs to settle..."
deadline=$(( $(date +%s) + SETTLE_TIMEOUT ))
pending="$installed"

while [ -n "$pending" ] && [ "$(date +%s)" -lt "$deadline" ]; do
    snapshot="$(maison apps list 2>/dev/null)"
    if [ -z "$snapshot" ]; then
        sleep 5
        continue
    fi

    still=""
    for project in $pending; do
        # One tile per fragment: apps.App is entirely flat, so splitting the array
        # on "{" yields one object per line and no JSON parser is needed (jq is not
        # among the packages the template installs).
        fragment="$(printf '%s' "$snapshot" | tr '{' '\n' | grep -F "\"id\":\"$project\"" | head -1)"

        case "$fragment" in
            "")
                # Not on the list yet — the installer's placeholder tile appears
                # within a tick, so this is the very start of the install.
                still="$still $project"
                ;;
            *'"install_error"'*)
                detail="$(echo "$fragment" | sed -n 's/.*"install_error":"\([^"]*\)".*/\1/p')"
                log_error "$project: install FAILED: ${detail:-unknown error}"
                ;;
            *'"installing":true'*)
                still="$still $project"
                ;;
            *)
                log "$project: installed"
                ;;
        esac
    done

    pending="$still"
    [ -n "$pending" ] && sleep 5
done

for project in $pending; do
    log_warn "$project: still installing at the deadline - Maison is continuing in the background"
done

exit 0
