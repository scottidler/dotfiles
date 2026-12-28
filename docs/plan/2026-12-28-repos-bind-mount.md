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
- State file `/root/repos-move/state`: last completed step, which tree is authoritative (`premove | 4tb`), whether writers may have touched the 4TB tree, whether a rollback is `--no-copy`, whether the original is a partial copy, and whether `syncthing` is held. Lives outside both trees. A state file that lacks a key is refused.

### API Design

- `repos-move <mode>`, run as root, one lock across modes, log in `/var/log/repos-move.log`, final result in `/root/repos-move/status`.
- Before every `rsync`: source non-empty, the 4TB path is a mount from `/dev/mapper/4tb`, the destination carries the migration's own marker, source and destination do not overlap.
- An `lsof` or check that errors counts as a failure.
- `preflight`: SMART health of both disks; 4TB free space at least tree size plus 40G; inventory (dirty, unpushed, stashed, per worktree, expected repo count) to `/root/repos-move/`. It fails if `git` refuses any repo.
- `seed`: `rsync -aHAX --numeric-ids` while everything runs. No `--delete`, no excludes.
- `cutover`: order below.
- `resume`: reads the state file and finishes the move, finishes the rollback that was chosen (`--no-copy` included), or restores. After a cutover whose services did not all start, it starts them again.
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
9. Unmask and start `user@1000`; check the vault's `.stfolder`; only then unmask and start `syncthing`; start `docker` and `cron`. A service that does not start is logged and named in the status, and the run returns failure. It does not undo the move: the copy is proven and mounted by then. Repair the service, then `resume` starts what is missing and `verify` confirms it. A missing vault still undoes the move.

It runs under `systemd-run` (exact lines in the runbook), with a root console held open on the machine.

### Restore on failure

- Any failed step up to 8, and a missing vault in step 9: unmount if mounted, `chattr -i`, `rmdir /home/saidler/repos`, `mv -T repos.premove repos`, restore `fstab`, `crypttab` and guards, `daemon-reload`, unmask, start what was stopped. Each action is skipped if it does not apply at that step.
- Once services may have written to the 4TB tree (step 9, or a boot after step 8), a restore first copies the changes back as a rollback does, so that work is not lost.
- If the unmount, the `fstab` edit or the rename fails, nothing but `user@1000` starts, so I can log in and repair. If the 4TB tree is still mounted then, the state file first records that it may have been written to.
- `fstab` counts by its fields, not by the exact line. A restore fails if any active entry still mounts something at `/home/saidler/repos`.
- Power loss or kill: the guards are already on disk, the state file names the authoritative tree, and `repos-move resume` finishes or restores. The runbook holds the same commands for typing by hand.

### Rollback (after a successful cutover)

- Stops writers exactly as cutover steps 2 to 4.
- Before the first write, checks that root free space is at least the full size of every new or changed file (from an `rsync` dry run, whole blocks counted) and aborts otherwise. Then `rsync -aHAXc --numeric-ids --delete --backup --backup-dir=/home/saidler/repos.premove-displaced 4tb/repos/ repos.premove/`. The result mirrors the current tree, deletions included, so git refs stay consistent. Every replaced or deleted original is kept in the backup directory.
- Proves as in step 7, then restores as above, `crypttab`, guards and cron included.
- `rollback --no-copy`, for a dead 4TB disk: restores `repos.premove` as it is. Work done since cutover is lost unless pushed. It prints that and asks for a typed confirmation. The choice is on disk before anything stops, so `resume` keeps to it.
- After `rollback --no-copy`, `syncthing` stays masked, also across a reboot. Its index is outside the tree, so with the old vault it would send deletions and old versions to the peers, which may hold the only good copy. The status gives the command that releases it, to run once the vault is reconciled. `preflight` and `cutover` refuse until then.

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
- Tests: empty source aborts; unmounted or unmarked destination aborts; a planted content difference with unchanged size and mtime fails the proof; a `0775` source ends at `0750` with a passing proof; a failure after each step from 5 to 8, and a missing vault in step 9, restores the original; a service that does not start in step 9 is reported and leaves the move in place; `resume` after a kill; rollback keeps displaced files.
- **Success criteria:** `bash bin/repos-move-test.sh` exits 0; `otto ci` exits 0.

### Operator runbook (mine, after the build merges)

1. `sudo apt install smartmontools`: `preflight` stops without `smartctl`.
2. `systemctl --user restart sweep-repos-watchdog.service`: the running process still has the old script.
3. `sudo install -D -m 0755 /home/saidler/repos/scottidler/dotfiles/bin/repos-move /root/repos-move/repos-move`
4. Spike on a scratch directory and a scratch disk image: the `fstab` line, a missing source, an absent disk, a bad key, and `rename` across the bind. Pass: SSH login works within 2 minutes of boot, `docker` stays down, the alert arrives.
5. `find /home/saidler/.ssh/authorized_keys -type l`: any output means stop. (`~/.ssh/config` already links into `repos`; it is client config.)
6. `sudo /root/repos-move/repos-move preflight`, then push what can be pushed.
7. Enable Syncthing versioning here and on each peer.
8. `sudo /root/repos-move/repos-move seed`
9. Log in as root on the console of the machine and stay logged in. Every session of `saidler`, SSH included, ends in the next step.
10. `systemd-run --collect --unit=repos-cutover /root/repos-move/repos-move cutover`, then read `/root/repos-move/status`. Progress: `tail -f /var/log/repos-move.log`.
    - `DEGRADED`: the move is done, a service did not start. Repair it, then run `resume` as below.
    - `RESTORE INCOMPLETE` or `NOT fully in service`: read the log, repair, then run `resume` as below.
11. `/root/repos-move/repos-move verify`
12. Reboot, then `sudo /root/repos-move/repos-move verify` again.
13. Apply the new crontab with `manifest` in both repos.

The other modes that end my sessions:

- `systemd-run --collect --unit=repos-resume /root/repos-move/repos-move resume`
- `systemd-run --collect --unit=repos-rollback /root/repos-move/repos-move rollback`
- `systemd-run --collect --pty --unit=repos-rollback /root/repos-move/repos-move rollback --no-copy`, from the root console only. `--pty` is for this mode alone: it asks a question, and from a session of `saidler` the terminal closes half way.
- `--collect` drops the unit after a failure. Without it, the same `--unit` name is refused until `systemctl reset-failed`.

#### Recovery by hand

Only if `resume` cannot run, as root on the console. First, which tree is current:

- `grep tree= /root/repos-move/state`
- If that file is damaged: with an active `/home/saidler/repos` line in `/etc/fstab`, the 4TB tree is current. Without one, the original is, unless `/var/log/repos-move.log` has a line `step 6: rollback: copy the changes` with no `proven:` line after it. Then the 4TB tree is.

The original is current (`premove`). Skip the lines that do not apply:

```
umount /home/saidler/repos
nano /etc/fstab       # delete the line that mounts /home/saidler/repos
nano /etc/crypttab    # delete ",nofail" from the 4tb line
chattr -i /home/saidler/repos
rmdir /home/saidler/repos
mv --no-copy -T /home/saidler/repos.premove /home/saidler/repos
rm /etc/systemd/system/{docker,cron,user@1000}.service.d/50-repos-mounted.conf
rm /etc/systemd/user/{borg,cortex,syncthing}.service.d/50-repos-mounted.conf
rm /etc/systemd/system/repos-mounted.service /etc/systemd/system/repos-mounted-alert.service
systemctl daemon-reload
systemctl --runtime unmask user@1000.service
systemctl --global unmask syncthing.service
systemctl start user@1000.service docker.socket docker.service cron.service anacron.timer
```

- If `rmdir` says the directory is not empty, do not delete it: rename it with `mv --no-copy -T /home/saidler/repos /home/saidler/repos.stray.1`, and merge it later.
- Leave out the `syncthing` line if `grep syncthing= /root/repos-move/state` prints `held`, or if work done since the cutover was given up.

The 4TB tree is current (`4tb`):

```
findmnt /media/saidler/4tb
echo '/media/saidler/4tb/repos /home/saidler/repos none bind,nofail,x-systemd.requires-mounts-for=/media/saidler/4tb 0 0' >> /etc/fstab    # only if it is not there
systemctl daemon-reload
systemctl start home-saidler-repos.mount repos-mounted.service
ls -d /home/saidler/repos/.repos-on-4tb /home/saidler/repos/scottidler/obsidian/.stfolder
systemctl --runtime unmask user@1000.service
systemctl --global unmask syncthing.service
systemctl start user@1000.service docker.socket docker.service cron.service anacron.timer
```

- Stop before the `unmask` lines if `ls` misses either path.

## Acceptance Criteria

- [ ] `findmnt -no SOURCE /home/saidler/repos` prints `/dev/mapper/4tb[/repos]` after a reboot.
  - Observed on main: `findmnt -no SOURCE /home/saidler/repos` exit 1, no output (not a mount). Needs runbook step 12.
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
- 2026-12-28: keep the pre-flight git inventory; runbook step 6 uses it.
- 2026-12-28: the `dotfiles` cron line is gated by `primary-host`; the `scottidler/claude` block is not, so removing it affects every host that applies that manifest. Accepted.
- 2026-12-28: mode `0750` is set on the source before the copy, not on the destination after it.
- 2026-12-28: a `docker`, `cron` or other service that does not start in step 9 no longer undoes the move. The implementation audit prompted this: the copy is proven by then, and undoing it writes into the only untouched original and ends every session again for an unrelated fault. Storage failures and a missing vault still undo.
- 2026-12-28: `syncthing` stays masked after `rollback --no-copy` until I release it by hand. The implementation audit found that the old vault would otherwise overwrite newer work on the peers.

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
