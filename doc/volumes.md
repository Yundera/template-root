# Volume policy: bind mount or named volume

The policy is defined in mesh-router-template-root, which deploys the `mesh`, `auth`,
`guard` and `maison` stacks under this template:
[`doc/volumes.md`](https://github.com/nsl-sh/mesh-router-template-root/blob/main/doc/volumes.md).
It applies unchanged to the stacks this repo deploys (`yundera`, `kopia`).

In short:

| Kind of data | Mount | Backed up |
|---|---|---|
| **Persistent:** user data, or state the owner would have to re-create by hand | bind mount, `/DATA/AppData/<stack>/…` | **yes** |
| **Semi-transient:** survives a restart, but the box rebuilds it or does fine without it; may be lost on migration or host failure | **named volume** | no |
| **Template-rendered config** written by the self-check on the host | bind mount (`:ro` where read-only) | no, re-rendered |
| **Shared between stacks** | bind mount under the writer's folder | follows the data's kind |
| **Host interfaces** (docker socket, `/DATA` for backup/restore, `/etc/localtime`) | bind mount, `:ro` where possible | n/a |
| **Scratch** that must not survive a restart | `tmpfs` | n/a |

**A bind mount under `AppData` means "this matters"; a named volume means "nice to keep, fine
to lose".** A stack holding persistent data must not declare `backup: skip` (or must back it
up another way), and a stack that skips must hold no persistent data.

## Yundera specifics

- Named volumes live in `/var/lib/docker/volumes`, on the root disk, not under `/DATA`.
  Neither the root migration (`root-migration.md`) nor a host move carries them over. That is
  intended for semi-transient data, so do not add copy steps for them to a migration.
- A named volume is one more thing `docker compose down --volumes` deletes, and a migration
  that runs `down` must keep that in mind. This is why kopia-engine's `/run/maison-ops` is a
  `tmpfs`, not a named volume (see the comment in `stacks/kopia/docker-compose.yml`).

## Where each stack stands

Aligned on 2026-12-17 (`scripts/migrations/2026-12-17-10-semi-transient-volumes.sh` copies
the old directories into the new volumes; they stay behind, unread, until a later release
removes them).

| Stack | Path / volume | Kind | Mount |
|---|---|---|---|
| yundera | `yundera_admin-gate-data` | semi-transient (admin gate sessions, uid 65534) | named volume |
| yundera | `admin/` → admin-app `/app/data` | **persistent**: `migration-grants.json` (the owner's permissions for migration requests), `migration-orders.json` (keeps a re-pushed order from running twice); also `identity-state.json` (harmless to lose) | bind, carried by a migration, **not backed up** (the stack skips) |
| yundera | `/DATA/AppData/yundera` → `/yundera` | template tree and env files, read for display | bind `:ro` |
| yundera | docker socket, `/etc/localtime` | host interfaces | bind |
| kopia | `kopia_gate-data` | semi-transient (kopia gate sessions) | named volume |
| kopia | `/DATA` (kopia-app, kopia-engine) | host interface: reads every app's data, writes restores | bind (`rshared`) |
| kopia | engine `cache/`, `logs/` under `/DATA/AppData/kopia` | semi-transient, inside the `/DATA` host mount | bind, excluded from backup |
| kopia | `/run/maison-ops` | scratch | `tmpfs` |

Both stacks declare `backup: skip`. The kopia stack holds no persistent data. The yundera
stack holds one piece, admin-app's `admin/` folder: it travels with a box migration (a bind
mount under `/DATA`) but is **not backed up**, an open gap against the policy. The box's
real configuration (`.pcs.env`, `.pcs.secret.env`) is written by the orchestrator at
provisioning and re-delivered by it, not restored from a backup. The persistent state a
PCS does hold on the platform side (the local account, Dex's registered clients) is in the
mesh template's auth stack, which is backed up.
