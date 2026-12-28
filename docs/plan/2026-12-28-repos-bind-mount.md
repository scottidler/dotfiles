# Planning Doc: move `~/repos` to the 4TB disk with a bind mount (`ripr`)

**Author:** Scott Idler
**Date:** 2026-12-28
**Status:** Implemented
**Review Passes Completed:** 3/5

## Summary

- Move `/home/saidler/repos` to `/media/saidler/4tb/repos` and bind-mount it back at the same path.
- Every build in every repo and worktree then lands on the 4TB disk with no job, symlink or hook.
- The old tree stays on the root disk until I order it removed.

## Problem Statement

### Background

- `ripr` root (913G) filled on 2026-12-28 and `thread-watch.service` died with `ENOSPC`.
- `relocate-targets` moves `target/` to the 4TB disk at 02:00. New worktrees build on root until then, `.wt/` worktrees are never scanned, and a move fails while a build writes.

### Problem

- Build output lands on the root disk by default.

### Goals

- New build output under `~/repos` lands on the 4TB disk from the first build.
- No file under `/home/saidler/repos` is lost by the move: two complete copies on two disks exist until I order one removed. The content behind the `target` symlinks has one copy and is build output.
- A missing 4TB disk fails loudly. Nothing writes to the root disk in its place.

### Non-Goals

- Backups. I found no `restic` or `borg` install; after `repos.premove` is removed there is one copy on one disk, as today. Parked until I pick a backup target.
- Removing `/home/saidler/repos.premove`. Separate order.
- Pruning `cargo-target`, rotating `clyde` logs, moving `~/.cache`.

## Proposed Solution

### Overview

- `bin/repos-move`, one script with modes: `preflight | seed | cutover | resume | verify | rollback`. Absolute paths only: `~` is `/root` when it runs.
- `sweep-repos` learns that real `target/` directories sit on the target disk, `.wt/` worktrees included.
- Both `relocate-targets` cron installers go: the mount does that job.

### Architecture

- `/etc/fstab`: `/media/saidler/4tb/repos /home/saidler/repos none bind,nofail,x-systemd.requires-mounts-for=/media/saidler/4tb 0 0`
- `/etc/crypttab`: add `nofail` to the `4tb` line.
- The empty mountpoint on root gets `chattr +i`: nothing, root included, can create files there while unmounted.
- `preflight` runs `chmod 0750 /home/saidler/repos` before any copy, so `rsync` carries the mode and the proof agrees; `verify` asserts it on the mounted tree.
- `repos-mounted.service` (system, `After=home-saidler-repos.mount`): passes only when `findmnt` shows `/dev/mapper/4tb[/repos]` at `/home/saidler/repos` and the marker `.repos-on-4tb` exists. On failure it sends the `ntfy` alert, reading nothing under `repos`. This also catches the empty directory `systemd` creates for a missing bind source.
- Guards are real files in `/etc`, never symlinks into `repos`:
  - `docker.service`: `Requires=` + `After=repos-mounted.service` (fail closed; Tailscale stays up).
  - `user@1000.service` and `cron.service`: `After=` + `Wants=repos-mounted.service`. A hard `Requires=` could lock me out.
- User units (`borg`, `cortex`, `syncthing`): `AssertPathExists=/home/saidler/repos/.repos-on-4tb`.

### Data Model

- Paths are unchanged, so absolute worktree pointers and the 150 `target` symlinks stay valid.
- State file `/root/repos-move/state`: last completed step, and which tree is authoritative (`premove | 4tb`). Lives outside both trees.

### API Design

- `repos-move <mode>`, run as root, one lock across modes, log in `/var/log/repos-move.log`, final result in `/root/repos-move/status`.
- Before every `rsync`: source non-empty, the 4TB path is a mount from `/dev/mapper/4tb`, the destination carries the migration's own marker, source and destination do not overlap.
- An `lsof` or check that errors counts as a failure.
- `preflight`: SMART health of both disks; 4TB free space at least tree size plus 40G; inventory (dirty, unpushed, stashed, per worktree, expected repo count) to `/root/repos-move/`. It fails if `git` refuses any repo.
- `seed`: `rsync -aHAX --numeric-ids` while everything runs. No `--delete`, no excludes.
- `cutover`: order below.
- `resume`: reads the state file and either finishes or restores.
- `verify`: mount source, inode identity, marker, services, containers.
- `rollback`: below.

### Cutover order

1. Install the guards and `repos-mounted.service` inactive, record state.
2. Stop `cron`, `anacron.service`, `anacron.timer`, `docker.socket`, `docker`; wait until no cron child survives.
3. Mask `syncthing`. Runtime-mask and stop `user@1000.service`, then terminate `user-1000.slice` (SSH and desktop sessions live outside `user@`).
4. Abort if `lsof +D` shows any process on the tree. Re-check 4TB free space.
5. `mv -T /home/saidler/repos /home/saidler/repos.premove`; `mkdir`; `chattr +i` the empty directory. `lsof` on `repos.premove` must be empty.
6. Final `rsync -aHAX --numeric-ids --delete repos.premove/ 4tb/repos/`.
7. Prove, all required:
   - `rsync -aHAXnc -i --delete` exits 0 with no output.
   - `find` manifests are identical: path, type, mode, owner, link target, and size and mtime for files only.
   - `git fsck` passes on every object store (not worktrees, whose absolute pointers are dead until the mount), and the count equals the `preflight` count.
   - `lsof` on `repos.premove` is still empty.
8. Write the marker, edit `fstab` and `crypttab` (backups kept), `daemon-reload`, mount, start `repos-mounted.service`.
9. Unmask and start `user@1000`; check the vault's `.stfolder`; only then unmask and start `syncthing`; start `docker` and `cron`.

It runs as `sudo systemd-run --unit=repos-cutover /root/repos-move/repos-move cutover`, with a root console held open on the machine.

### Restore on failure

- Any failed step: unmount if mounted, `chattr -i`, `rmdir /home/saidler/repos`, `mv -T repos.premove repos`, restore `fstab`, `crypttab` and guards, `daemon-reload`, unmask, start what was stopped. Each action is skipped if it does not apply at that step.
- Power loss or kill: the guards are already on disk, the state file names the authoritative tree, and `repos-move resume` finishes or restores. The runbook holds the same commands for typing by hand.

### Rollback (after a successful cutover)

- Stops writers exactly as cutover steps 2 to 4.
- Before the first write, checks that root free space is at least the full size of every new or changed file (from an `rsync` dry run) and aborts otherwise. Then `rsync -aHAX --numeric-ids --delete --backup --backup-dir=/home/saidler/repos.premove-displaced 4tb/repos/ repos.premove/`. The result mirrors the current tree, deletions included, so git refs stay consistent. Every replaced or deleted original is kept in the backup directory.
- Proves as in step 7, then restores as above, `crypttab`, guards and cron included.
- `rollback --no-copy`, for a dead 4TB disk: restores `repos.premove` as it is. Work done since cutover is lost unless pushed. It prints that and asks for a typed confirmation.

### Implementation Plan

Phases change repo files only. None touches the system.

#### Phase 1: `sweep-repos` works with repos on the target disk
**Model:** opus
- `is_relocated`: a `target/` counts when its resolved directory has the same device as `TARGET_DISK`, symlinked or not.
- `list_manifests` also yields worktrees under `<repo>/.wt/`.
- `require_dest_mounted`: refuse when `DEST` is on the same device as `/`, or when `DEST` and `ROOT` overlap.
- **Success criteria:** `bash bin/sweep-repos-test.sh` passes with new cases for all three rules; each new case fails when its fix is reverted.

#### Phase 2: retire both `relocate-targets` cron installers
**Model:** sonnet
- `scottidler/dotfiles` `manifest.yml`: drop the `relocate-targets` line; keep `memwatch`.
- `scottidler/claude` `manifest.yml:117-122`: drop the block that installs the same job.
- **Success criteria:** `rg -c 'relocate-targets --dest|0 2 \* \* \*.*relocate' manifest.yml` prints nothing in either repo.

#### Phase 3: `bin/repos-move`
**Model:** opus
- The script, plus `bin/repos-move-test.sh` wired into `.otto.yml` `test`. Paths and mount checks are overridable so tests run on scratch directories with no root.
- Tests: empty source aborts; unmounted or unmarked destination aborts; a planted content difference with unchanged size and mtime fails the proof; a `0775` source ends at `0750` with a passing proof; a failure after each step from 5 to 9 restores the original; `resume` after a kill; rollback keeps displaced files.
- **Success criteria:** `bash bin/repos-move-test.sh` exits 0; `otto ci` exits 0.

### Operator runbook (mine, after the build merges)

1. `sudo install -D -m 0755 /home/saidler/repos/scottidler/dotfiles/bin/repos-move /root/repos-move/repos-move`
2. Spike on a scratch directory and a scratch disk image: the `fstab` line, a missing source, an absent disk, a bad key, and `rename` across the bind. Pass: SSH login works within 2 minutes of boot, `docker` stays down, the alert arrives.
3. `find /home/saidler/.ssh/authorized_keys -type l`: any output means stop. (`~/.ssh/config` already links into `repos`; it is client config.)
4. `repos-move preflight`, then push what can be pushed.
5. Enable Syncthing versioning here and on each peer.
6. `repos-move seed`.
7. `repos-move cutover`, read `/root/repos-move/status`, then `repos-move verify`.
8. Reboot, then `repos-move verify` again.
9. Apply the new crontab with `manifest` in both repos.

## Acceptance Criteria

- [ ] `findmnt -no SOURCE /home/saidler/repos` prints `/dev/mapper/4tb[/repos]` after a reboot.
  - Observed on main: `findmnt -no SOURCE /home/saidler/repos` exit 1, no output (not a mount). Needs runbook step 8.
- [ ] `test -e /home/saidler/repos/.repos-on-4tb` exits 0.
  - Observed on main: cannot run yet, Phase 3 builds the script that creates it.
- [ ] `crontab -l | grep -c relocate-targets` prints 0.
  - Observed on main: prints 1.
- [ ] `systemctl --user is-active borg cortex syncthing` prints `active` three times.
  - Observed on main: `active`, `active`, `active`.
- [ ] `repos-move verify` exits 0.
  - Observed on main: cannot run yet, Phase 3 builds it.

## Resolved Decisions

- 2026-12-28: bind mount, not symlink or hardlink. Paths stay identical; hardlinks cannot cross disks.
- 2026-12-28: copy everything, `target/` included. Some directories named `target` hold tracked source.
- 2026-12-28: keep `repos.premove` as the second copy instead of requiring another machine.
- 2026-12-28: retire relocation; keep the existing `target` symlinks.
- 2026-12-28: `docker` fails closed without the mount; `user@1000` only wants it (no lockout).
- 2026-12-28: keep the checksum proof and `git fsck`; `rsync` exit codes alone do not meet the no-loss goal.
- 2026-12-28: rollback needs no ENOSPC workaround beyond a free-space check: it copies only changes into `repos.premove`.
- 2026-12-28: keep the pre-flight git inventory; runbook step 4 uses it.
- 2026-12-28: the `dotfiles` cron line is gated by `primary-host`; the `scottidler/claude` block is not, so removing it affects every host that applies that manifest. Accepted.
- 2026-12-28: mode `0750` is set on the source before the copy, not on the destination after it.

## Alternatives Considered

### Symlink `/home/saidler/repos`
- Resolves to a different canonical path; tools that canonicalize see a move. Rejected.

### Cargo `build-dir`
- Tried 2026-10-16 and dropped: `cargo-sweep` ignores it.

### Keep `relocate-targets`
- Leaves the gaps that caused the failure.

## Technical Considerations

### Dependencies
- The 4TB disk unlocks at boot from a key file on the root disk.

### Blast Radius
- Repos: `scottidler/dotfiles`, `scottidler/claude` (one `manifest.yml` block). Merge both before the runbook.
- System: `fstab`, `crypttab`, unit drop-ins, one new unit. Every service, session and container that reads `repos` restarts, `caddy` and `authelia` included.
- Syncthing peers: versioning is turned on there.

### Performance
- Same SSD model on both disks. `rename` between `/home/saidler/repos` and `/media/saidler/4tb` returns `EXDEV`.

### Security
- Both disks are LUKS encrypted. `rsync` runs as root to keep ownership (two `root`-owned fixture directories).

### Testing Strategy
- Script tests on scratch directories; spike for mount and boot behavior; `verify` before and after reboot.

### Rollout Plan
- Build and merge Phases 1 to 3, then the runbook.

## Risks and Mitigations

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| A writer changes files during the move | Med | High | stop sessions and services, `lsof` before and after rename |
| Vault deletions sync to the phone | Low | High | `syncthing` masked until `.stfolder` check, versioning on |
| 4TB absent or locked at boot | Low | High | `nofail`, immutable mountpoint, `repos-mounted.service`, boot spike |
| Power loss mid-cutover | Low | High | guards first, state file, `resume` |
| `dotfiles` links dangle, agents run with no guard hooks | Low | High | alert on mount failure |
| 4TB fills (306G free, 172G to move) | High | Med | `sweep-repos` fix with `.wt/`; pruning tracked separately |
| pnpm hardlinks to `/home/saidler/.local/share/pnpm` split | High | Low | contents copy intact; more space used |

## Open Questions

## References

- `HOME/bin/sweep-repos`, `manifest.yml` `crontab` block
- Panel round 1: `/home/saidler/.cache/review-panel/runs/006dea1a/synthesis.md`
- Panel round 2 (disputes): same run directory; all items closed
