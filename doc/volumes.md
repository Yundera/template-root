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

## Current state (2026-12-17)

| Stack | Path | Kind | Mount today | Matches policy |
|---|---|---|---|---|
| yundera | `admin/gate-data` | semi-transient (gate sessions) | bind | **no**: named volume (mind the 65534 ownership note in the compose) |
| yundera | `admin` → `/app/data` | semi-transient (`identity-state.json`, last identity push applied; the orchestrator re-pushes) | bind | **no**: named volume |
| yundera | `/DATA/AppData/yundera` → `/yundera` `:ro` | template tree and env files, read for display | bind `:ro` | yes |
| yundera | docker socket, `/etc/localtime` | host interfaces | bind | yes |
| kopia | `gate-data` | semi-transient (gate sessions) | bind | **no**: named volume |
| kopia | `/DATA` (kopia-app, kopia-engine) | host interface: reads every app's data, writes restores | bind (`rshared`) | yes |
| kopia | engine `cache/`, `logs/` under `/DATA/AppData/kopia` | semi-transient | bind (through `/DATA`), excluded from backup | acceptable: it sits inside the `/DATA` host mount |
| kopia | `/run/maison-ops` | scratch | `tmpfs` | yes |

Both stacks declare `backup: skip` and, under this policy, hold no persistent data of their
own. The box's real configuration (`.pcs.env`, `.pcs.secret.env`) is written by the
orchestrator at provisioning and re-delivered by it, not restored from a backup.
