# Implementation notes: move `~/repos` to the 4TB disk with a bind mount

## Phase 1: `sweep-repos` works with repos on the target disk
### Design decisions
- Overlap is checked twice: `HOME/bin/sweep-repos:require_dest_mounted` compares the two real paths, then their positions on disk from the new `disk_path` (device plus path inside the filesystem, from `findmnt`). Behind the bind mount `/media/saidler/4tb` holds `/home/saidler/repos` and the two paths share no prefix. Without the second check, `--dest /media/saidler/4tb` listed a repo's own `target/` as an orphan and removed it in the fixture.
- No test seam in the script. The "same device as `/`" case runs the unmodified script in a `chroot` whose `/` is a scratch tmpfs, inside the test's rootless namespace (`bin/sweep-repos-test.sh:in_jail`). The device rule for `is_relocated` uses tmpfs mounts and a bind mount. There is no override for production to trip.
- `list_manifests` reads `.wt/` from disk, not from `git worktree list`: a directory `git` already pruned still holds a `target/`. The scan starts at each `.wt` and reads two levels, so it never enters `target/`.
- A failed `.wt` scan fails the whole enumeration, so the orphan pass aborts, as it does for a failed `.bare` listing. A worktree removed during the scan is not a failure (`-ignore_readdir_race`).
- `sort -zu` in `list_manifests`: `git` also lists a `.wt/` worktree that belongs to a bare container, and it must not be swept twice.
- `is_relocated` does not fall back to an existing ancestor when `TARGET_DISK` is missing: the ancestor is on `/`, which would match every local `target/`.
### Deviations
- The old test "same-device DEST" pinned a refusal that is now wrong. Its fixture (`DEST` inside `ROOT`) became the "dest in root" overlap case, and "shared disk" pins the opposite: same disk, no overlap, the pass runs.
- An abort was added that the doc does not name: `DEST` or `ROOT` whose filesystem `findmnt` cannot report. The pass fails closed.
### Tradeoffs
- Device of `/` vs a mountpoint check on `TARGET_DISK`: the doc's rule. It does not catch an unmounted disk whose mountpoint is on a third filesystem. On `ripr`, `/media` is on `/`.
- `is_relocated` with an unmounted `TARGET_DISK` whose empty mountpoint exists on `/`: local targets on `/` now match, and the free space read is that of `/` too. The old path rule matched nothing there. Kept as the doc's rule: the sweep frees space on the filesystem it measured.
### Open questions
- `relocate-targets` (in `scottidler/claude`) still refuses a `DEST` on the same device as `ROOT`, so after the move a manual run on `ripr` stops with "drive not mounted?". Harmless, since the mount does its job. Is that message acceptable, or should the script be retired as well as its cron lines?
### Tests proven to fail

```bite
[
  {
    "break": "the mount guard compares DEST with ROOT again, not with /",
    "file": "HOME/bin/sweep-repos",
    "old": "\"${dest_dev}\" == \"$(dev_of /)\"",
    "new": "\"${dest_dev}\" == \"$(dev_of \"${root}\")\"",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "shared disk: exit 0",
      "shared disk: the orphan pass runs and removes only the orphan",
      "root disk: exit 1",
      "root disk: aborted",
      "root disk: zero removals"
    ]
  },
  {
    "break": "no overlap check at all",
    "file": "HOME/bin/sweep-repos",
    "old": "if nested \"${dest}\" \"${root}\" || nested \"${dest_disk}\" \"${root_disk}\"; then",
    "new": "if false; then",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "dest in root: aborted",
      "dest in root: zero removals"
    ]
  },
  {
    "break": "overlap is judged only by position on disk",
    "file": "HOME/bin/sweep-repos",
    "old": "if nested \"${dest}\" \"${root}\" || nested \"${dest_disk}\" \"${root_disk}\"; then",
    "new": "if nested \"${dest_disk}\" \"${root_disk}\"; then",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "root below dest: aborted",
      "root below dest: zero removals"
    ]
  },
  {
    "break": "overlap is judged only by path",
    "file": "HOME/bin/sweep-repos",
    "old": "if nested \"${dest}\" \"${root}\" || nested \"${dest_disk}\" \"${root_disk}\"; then",
    "new": "if nested \"${dest}\" \"${root}\"; then",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "dest holds the bind source: aborted",
      "dest holds the bind source: a repo target dir survives",
      "dest inside the bind source: aborted",
      "dest inside the bind source: zero removals"
    ]
  },
  {
    "break": "is_relocated matches the resolved path prefix again",
    "file": "HOME/bin/sweep-repos",
    "old": "[[ \"${target_dev}\" == \"${disk_dev}\" ]]",
    "new": "[[ \"$(readlink -f \"${repo}/target\")\" == \"${TARGET_DISK}\"/* ]]",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "on the target disk: a real target dir is swept"
    ]
  },
  {
    "break": "is_relocated refuses symlinks",
    "file": "HOME/bin/sweep-repos",
    "old": "[[ \"${target_dev}\" == \"${disk_dev}\" ]]",
    "new": "[[ ! -L \"${repo}/target\" && \"${target_dev}\" == \"${disk_dev}\" ]]",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "on the target disk: a linked target is swept"
    ]
  },
  {
    "break": "is_relocated reads the device of the link, not of the dir it names",
    "file": "HOME/bin/sweep-repos",
    "old": "stat -L -c %d -- \"${repo}/target\"",
    "new": "stat -c %d -- \"${repo}/target\"",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "on the target disk: a link that leaves the disk is not swept"
    ]
  },
  {
    "break": "is_relocated accepts any device",
    "file": "HOME/bin/sweep-repos",
    "old": "[[ \"${target_dev}\" == \"${disk_dev}\" ]]",
    "new": "[[ -n \"${target_dev}\" ]]",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "on another disk: a real target dir is not swept"
    ]
  },
  {
    "break": "a missing target disk matches every target",
    "file": "HOME/bin/sweep-repos",
    "old": "\"${TARGET_DISK}\" 2>/dev/null)\" || return 1",
    "new": "\"${TARGET_DISK}\" 2>/dev/null)\" || disk_dev=\"${target_dev}\"",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      "no target disk: nothing is swept"
    ]
  },
  {
    "break": "list_manifests skips .wt again",
    "file": "HOME/bin/sweep-repos",
    "old": "if (( ${#wt_dirs[@]} )); then",
    "new": "if false; then",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      ".wt: the worktree is swept",
      ".wt: the worktree targets count as live"
    ]
  },
  {
    "break": "the enumeration keeps duplicates",
    "file": "HOME/bin/sweep-repos",
    "old": "} | sort -zu",
    "new": "} | sort -z",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      ".wt: a worktree git also lists is swept once"
    ]
  },
  {
    "break": "the .wt scan has no depth limit",
    "file": "HOME/bin/sweep-repos",
    "old": "-ignore_readdir_race -mindepth 2 -maxdepth 2",
    "new": "-ignore_readdir_race -mindepth 2",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      ".wt: nothing deeper is swept"
    ]
  },
  {
    "break": "a .wt scan that succeeds is taken as a failure",
    "file": "HOME/bin/sweep-repos",
    "old": "-mindepth 2 -maxdepth 2 -name Cargo.toml -type f -print0 || status=1",
    "new": "-mindepth 2 -maxdepth 2 -name Cargo.toml -type f -print0 ; status=1",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      ".wt: exit 0",
      ".wt: the orphan pass still removes the orphan"
    ]
  },
  {
    "break": "a failed .wt scan is ignored",
    "file": "HOME/bin/sweep-repos",
    "old": "-mindepth 2 -maxdepth 2 -name Cargo.toml -type f -print0 || status=1",
    "new": "-mindepth 2 -maxdepth 2 -name Cargo.toml -type f -print0 || true",
    "run": "bash bin/sweep-repos-test.sh",
    "tests": [
      ".wt scan failure: exit 1",
      ".wt scan failure: zero removals"
    ]
  }
]
```

## Phase 2: retire both `relocate-targets` cron installers
### Design decisions
- `manifest.yml:crontab` is now one `echo ... | crontab -` line for `memwatch`. The `reloc_dest` case, its DEST comment, the `primary-host` gate and the brace group served only the removed line. The "replaces the whole user crontab" comment stays. `primary-host` itself stays: other entries use it.
- `scottidler/claude` half is commit `0821052f5e17e44d1c7d1e1caa9111435421fc9b` on branch `repos-bind-mount`: drops `relocate-targets-cron` and corrects the two statements in `HOME/.claude/skills/relocate-targets/SKILL.md` that said manifest wires up the cron. The skill and its script stay.
### Deviations
- The doc names only `manifest.yml` in `scottidler/claude`; `SKILL.md` was edited too, because the change made it false.
- `otto ci` in `scottidler/claude` is red: the `voice-guard` engine test "a judge that throws fails open" times out after 5000 ms. It fails the same way on a detached checkout of `origin/main` (`d9a3538`), so it was left alone. The three `claude plugin` steps the task never reached pass when run by hand.
### Tradeoffs
- No new test vs a fixture that runs the `crontab` block against a stub `crontab`: the change removes a line, and the fixture would only restate the manifest. The snippet was run once with `| crontab -` replaced by `| cat`; it printed the `memwatch` line alone.
### Open questions
- The removed `claude` block was also the only manifest step that made `~/bin/relocate-targets`. Existing links stay; a new host gets none. Is that acceptable for a skill that stays?
- Removing the entries changes no installed crontab on a host until the `dotfiles` `crontab` entry is applied there (runbook step 9 on `ripr`).
### Tests proven to fail

```bite
[
  {"no-new-tests": "Phase 2 only removes cron installer lines from manifest.yml and the skill text about them; no test reads the manifest, and one would only restate it. The success criterion is an rg over both manifests."}
]
```

## Phase 3: `bin/repos-move`
### Design decisions
- Two worlds, chosen by `bin/repos-move:enter_world`. Real root in the first user namespace always gets the real paths, and a `REPOS_MOVE_*` variable there stops the run. Anyone else must name a marked test directory: every path goes below it, and `systemctl`, `umount`, `chattr`, `docker`, `setpriv` and the rest must resolve to stubs inside it.
- The parent process supervises a worker process (`supervise`, `recover`). A shell error, a failed command, a signal or a killed worker are all one thing: a worker that did not return 0. The script has no `errexit`, so its suspension inside conditions cannot hide a failure.
- `tree=4tb` is written before the `fstab` edit, and `tree=premove` only after the `fstab` line is out (`mount_copy`, `do_restore`, `detach_copy`). A power loss can then not boot into a mounted tree that the state calls stale.
- `writers=1` goes to disk before the first service starts in step 9. A boot since the last state write counts as writers too (`plain_restore_is_safe`, `mode_resume`).
- Two markers. `/media/saidler/4tb/.repos-move-dest` sits beside the copy and holds its filesystem id and inode, so `--delete` and the proof never see it and it vouches for no other directory. `.repos-on-4tb` is written into the copy after the proof. A source that holds it is refused, and a rollback excludes it from copy and proof.
- `lsof -Q`: "nothing open" is then 0. A directory `lsof` cannot read is only a warning with exit 0, so any message that names the tree is an error (`no_open_files`).
- git runs as `saidler` through `setpriv` with no privileges, no optional locks, no lazy fetch, no `fsmonitor`, no hooks, and blanked clean filters (`owner_git`, `no_filters`).
- `list_stores` is the one count: a directory with `objects/`, `refs/` and `HEAD`. `.bare`, bare repos and submodules count once, linked worktrees not at all. For the proof, absolute alternates are moved to the tree under test and `GIT_WORK_TREE=/` replaces a dead `core.worktree`.
- Manifests are NUL-delimited. `//` separates path from link target, because `find` never prints it inside a path.
- `syncthing` is masked with `systemctl --global mask`: it needs no user manager and survives a reboot. `preflight` refuses a unit in `~/.config`, which would override it.
- The alert is its own unit (`OnFailure=`), so its retries do not hold up `user@1000`. The `ntfy` sender is copied from `~/.local/bin/ntfy-send` to `/usr/local/lib/repos-move/` in step 1. The topic is not repeated in this repo.
- The mount is started as `home-saidler-repos.mount`, so the `fstab` line is used the way a boot uses it.
- `mv --no-copy`: without it, `mv` falls back to copy and delete across disks.
### Deviations
- `git fsck` "passes on every object store" cannot hold: a read-only survey of the live tree on 2026-12-28 found 828 stores, 11 of which already fail (test fixtures in `go-gitea/gitea`, `gollum/gollum`, `gollum/gollum-lib`). `preflight` lists them in `/root/repos-move/fsck.known`. In the proof such a store must fail with the same status and output as its source, and a store that is not on the list must pass.
- "Any failed step restores the original" would lose work in step 9, where services already write to the 4TB tree. There the script stops the writers and runs the rollback copy first, so the original comes back with that work. If that copy fails, the 4TB tree stays in service. The same holds for a failed `resume` after a boot.
- Step 9 checks `.stfolder` before `user@1000` starts as well as before `syncthing`. A `borg` or `cortex` that does not start is logged and fails `verify`, but does not undo the move.
- Free space: what `seed` already copied counts as room. With the literal rule, step 4 would always abort after a seed.
- `cutover`, `resume` and `rollback` refuse to run from inside `user.slice`, because step 3 would kill them.
- A second rollback writes its originals to `repos.premove-displaced.2`, and so on. Into the same directory `rsync` would overwrite the first ones.
- `fstab` and `crypttab` come back from the backup only when nobody edited them since. Otherwise only this script's change is taken out.
- After `rollback --no-copy`, `seed` refuses to touch the 4TB tree until it is moved aside: it may hold the only copy of newer work.
- `rollback` excludes `.repos-on-4tb` from its commands, which the doc's command lines do not show.
- Step 4 also compares the repo count with `preflight`, so a repo cloned in between fails before the rename and not after the copy.
- After a restore, `repos` keeps mode `0750` from `preflight`.
### Tradeoffs
- Undo the whole move when `docker` or `cron` does not start in step 9 vs leave it mounted: the doc says any failed step restores, so it does.
- Real mounts in a private namespace vs a `findmnt` stub: the tests use a tmpfs mounted from the name `/dev/mapper/4tb`, so the script's own mount checks run unchanged.
- No drop of the page cache before the proof: the checksum may read cached pages of the last `rsync`.
### Open questions
- `smartctl` is not installed on `ripr`, and `preflight` stops without it. Install `smartmontools` before runbook step 4?
- `preflight` will refuse the live tree today: `/home/saidler/repos/scottidler/.wt-dotfiles-user-unit-failure-visibility` points to a worktree that is gone from `dotfiles/.git`. Remove it, or repair it?
- The runbook lines `repos-move resume` and `rollback` need the same `systemd-run` prefix as `cutover`, and `rollback --no-copy` needs `--pty`.
- Not exercised by any test, so the spike must cover it: a real `mount` and `umount` of the bind through systemd, `chattr +i` as real root, stopping `user@1000` and `user-1000.slice` with live sessions, the masks on a running manager, `docker` with its real dependency, `setpriv` to `saidler`, `smartctl` output, `lsof` over the full tree, the boot order with an absent or locked disk (the device timeout alone is 90 seconds), and the alert reaching the phone.
- Checked by hand without root: `systemd-analyze verify` on scratch copies of all units and drop-ins, `systemd-fstab-generator` on the new `fstab` (it writes `home-saidler-repos.mount` with `RequiresMountsFor=/media/saidler/4tb`), and `systemctl --root` for both masks.
### Tests proven to fail

```bite
[
  {
    "break": "anyone may run without a test root",
    "file": "bin/repos-move",
    "old": "[ -n \"$T\" ] || refuse \"must run as root\"",
    "new": "[ -n \"$T\" ] || exit 0",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: no test root and not root: refused"
    ]
  },
  {
    "break": "any directory is a test root",
    "file": "bin/repos-move",
    "old": "[ \"$T\" != / ] && [ -f \"$T/.repos-move-test-root\" ] || refuse \"not a marked test root: $T\"",
    "new": ": \"$T\"",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: a directory without the mark: refused",
      "guard: / as the test root: refused"
    ]
  },
  {
    "break": "a missing stub is not noticed",
    "file": "bin/repos-move",
    "old": "[ \"$path\" = \"$T/bin/$name\" ] || refuse",
    "new": "[ -n \"$path\" ] || refuse",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: a system command without a stub: refused"
    ]
  },
  {
    "break": "a path may leave the test root",
    "file": "bin/repos-move",
    "old": "*) refuse \"test path leaves the test root: $path\" ;;",
    "new": "*) ;;",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: a path that leaves the test root: refused"
    ]
  },
  {
    "break": "real root accepts test variables",
    "file": "bin/repos-move",
    "old": "REPOS_MOVE_*) refuse \"$name is set: test settings are refused for root\" ;;",
    "new": "REPOS_MOVE_*) ;;",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: real root refuses a test variable"
    ]
  },
  {
    "break": "real root keeps the caller's environment",
    "file": "bin/repos-move",
    "old": "*) export -n \"${name?}\" ;;",
    "new": "*) ;;",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: real root takes the real paths, a fixed PATH and no other variable"
    ]
  },
  {
    "break": "the fstab line loses nofail",
    "file": "bin/repos-move",
    "old": "none bind,nofail,x-systemd",
    "new": "none bind,x-systemd",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: the fstab line is the documented one"
    ]
  },
  {
    "break": "cutover may run inside the session it ends",
    "file": "bin/repos-move",
    "old": "    */user.slice/*) refuse",
    "new": "    */no.slice/*) refuse",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: cutover from a user session: refused"
    ]
  },
  {
    "break": "the script does not end with the call of main",
    "file": "bin/repos-move",
    "old": "\nmain \"$@\"\n",
    "new": "\nmain \"$@\"\n:\n",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: the last line is the call of main"
    ]
  },
  {
    "break": "the mode is not set",
    "file": "bin/repos-move",
    "old": "chmod 0750 -- \"$LIVE\" && [ \"$(stat -c %a -- \"$LIVE\")\" = 750 ] ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh preflight cutover",
    "tests": [
      "preflight: mode 0750"
    ]
  },
  {
    "break": "preflight writes into the tree",
    "file": "bin/repos-move",
    "old": "  chmod 0750 -- \"$LIVE\" && [",
    "new": "  : > \"$LIVE/.preflight\"; chmod 0750 -- \"$LIVE\" && [",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: changes nothing else in the tree"
    ]
  },
  {
    "break": "git runs what the repo config names",
    "file": "bin/repos-move",
    "old": "git -c core.fsmonitor=false",
    "new": "git -c core.bare=false",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: runs no program from a repo config"
    ]
  },
  {
    "break": "the inventory names no working tree",
    "file": "bin/repos-move",
    "old": "    printf 'worktree dirty=%s",
    "new": "    printf 'wt dirty=%s",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: inventory of a dirty clone",
      "preflight: inventory of its linked worktree"
    ]
  },
  {
    "break": "the inventory sees no stash",
    "file": "bin/repos-move",
    "old": "if owner_git -- --git-dir=\"$store\" show-ref -q --verify refs/stash",
    "new": "if false && owner_git -- --git-dir=\"$store\" show-ref -q --verify refs/stash",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: inventory of a stash"
    ]
  },
  {
    "break": "a bare container counts as a working tree",
    "file": "bin/repos-move",
    "old": "rev-parse --is-inside-work-tree 2>/dev/null)\" != true ]",
    "new": "rev-parse --is-inside-work-tree 2>/dev/null)\" = nothing ]",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: exit 0",
      "preflight: a bare container is no working tree"
    ]
  },
  {
    "break": "an empty .git file counts as a repo",
    "file": "bin/repos-move",
    "old": "if { [ -f \"$entry\" ] && [ ! -s \"$entry\" ]; } ||",
    "new": "if false ||",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: an empty .git file is no repo"
    ]
  },
  {
    "break": "preflight does not record the broken stores",
    "file": "bin/repos-move",
    "old": "printf '%s\\0' \"$name\" >> \"$known.new\" ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: names the store that already fails git fsck"
    ]
  },
  {
    "break": "a refused repo is ignored",
    "file": "bin/repos-move",
    "old": "  log \"inventory: $out\"\n  [ \"$refused\" = 0 ]",
    "new": "  log \"inventory: $out\"\n  true",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, git refuses a repo: refused"
    ]
  },
  {
    "break": "a failing disk is ignored",
    "file": "bin/repos-move",
    "old": "report=\"$(smartctl -H \"$disk\" 2>&1)\" && grep",
    "new": "report=\"$(smartctl -H \"$disk\" 2>&1)\"; true || grep",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, SMART failure: refused"
    ]
  },
  {
    "break": "the 40G headroom is gone",
    "file": "bin/repos-move",
    "old": "[ $((free + copied)) -ge $((size + HEADROOM)) ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, no room for tree plus 40G: refused"
    ]
  },
  {
    "break": "the 4TB mount is not checked",
    "file": "bin/repos-move",
    "old": "[ \"$(mount_source \"$DISK\")\" = \"$DISK_DEVICE\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight seed",
    "tests": [
      "preflight, disk not mounted: refused",
      "seed, unmounted destination: aborts, writes nothing"
    ]
  },
  {
    "break": "a marker in the source is accepted",
    "file": "bin/repos-move",
    "old": "[ ! -e \"$LIVE/$MARKER_NAME\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, a marker in the source: refused"
    ]
  },
  {
    "break": "an old premove is accepted",
    "file": "bin/repos-move",
    "old": "[ ! -e \"$PREMOVE\" ] && [ ! -L \"$PREMOVE\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, an old premove: refused"
    ]
  },
  {
    "break": "another fstab entry is accepted",
    "file": "bin/repos-move",
    "old": "if (other) exit 1;",
    "new": "",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, another fstab entry: refused"
    ]
  },
  {
    "break": "an empty source is accepted",
    "file": "bin/repos-move",
    "old": "  ! is_empty \"$LIVE\" || die \"source is empty: $LIVE\"\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh preflight seed",
    "tests": [
      "preflight, an empty source: refused",
      "seed, empty source: aborts"
    ]
  },
  {
    "break": "any destination is taken over",
    "file": "bin/repos-move",
    "old": "real_directory \"$DEST\" && is_empty \"$DEST\" || die \"$DEST exists",
    "new": "true || die \"$DEST exists",
    "run": "bash bin/repos-move-test.sh seed",
    "tests": [
      "seed, unmarked destination: aborts, writes nothing",
      "seed, another directory at the marked path: aborts"
    ]
  },
  {
    "break": "seed deletes",
    "file": "bin/repos-move",
    "old": "run rsync -aHAX --numeric-ids -- \"$LIVE/\"",
    "new": "run rsync -aHAX --delete --numeric-ids -- \"$LIVE/\"",
    "run": "bash bin/repos-move-test.sh seed",
    "tests": [
      "seed: does not delete"
    ]
  },
  {
    "break": "the result does not reach the status file",
    "file": "bin/repos-move",
    "old": "set_status \"OK cutover: $LIVE is",
    "new": "log \"OK cutover: $LIVE is",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: status"
    ]
  },
  {
    "break": "the final copy does not delete",
    "file": "bin/repos-move",
    "old": "run rsync -aHAX --numeric-ids --delete -- \"$PREMOVE/\"",
    "new": "run rsync -aHAX --numeric-ids -- \"$PREMOVE/\"",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: a file that is not in the source is gone from the copy"
    ]
  },
  {
    "break": "the marker also lands in the original",
    "file": "bin/repos-move",
    "old": "  need_state tree=4tb   # before",
    "new": "  touch \"$PREMOVE/$MARKER_NAME\"; need_state tree=4tb   # before",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the original is untouched at premove",
      "cutover: marker on the 4TB tree only"
    ]
  },
  {
    "break": "the mountpoint stays mutable",
    "file": "bin/repos-move",
    "old": "chattr +i -- \"$LIVE\" || die \"cannot make the mountpoint immutable\"\n  [[ \"$(lsattr -d -- \"$LIVE\")\" =~ ^[^\\ ]*i ]] || die \"the mountpoint is not immutable\"",
    "new": ":",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the empty mountpoint is immutable"
    ]
  },
  {
    "break": "the fstab line is added twice",
    "file": "bin/repos-move",
    "old": "if (!found) print line",
    "new": "if (!found) { print line; print line }",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: fstab gains exactly one line"
    ]
  },
  {
    "break": "every crypttab line gets nofail",
    "file": "bin/repos-move",
    "old": "    $1 == \"4tb\" {\n      entries++",
    "new": "    $1 != \"\" {\n      if ($1 == \"4tb\") entries++",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: crypttab gains nofail on the 4tb line only"
    ]
  },
  {
    "break": "containers are not started",
    "file": "bin/repos-move",
    "old": "  start_containers\n  need_state op=complete",
    "new": "  need_state op=complete",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: containers run again, also one without a restart policy"
    ]
  },
  {
    "break": "the runtime mask stays",
    "file": "bin/repos-move",
    "old": "unmask_user_manager() { systemctl",
    "new": "unmask_user_manager() { : systemctl",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: exit 0",
      "cutover: everything runs again",
      "cutover: no mask left, every guard is a real file"
    ]
  },
  {
    "break": "docker only wants the mount",
    "file": "bin/repos-move",
    "old": "printf '[Unit]\\nRequires=",
    "new": "printf '[Unit]\\nWants=",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: docker requires the mount"
    ]
  },
  {
    "break": "sessions and cron require the mount",
    "file": "bin/repos-move",
    "old": "user@*|cron.service.d) printf '[Unit]\\nWants=",
    "new": "user@*|cron.service.d) printf '[Unit]\\nRequires=",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: user@1000 only wants the mount",
      "cutover: cron only wants the mount"
    ]
  },
  {
    "break": "user units have a condition, not an assertion",
    "file": "bin/repos-move",
    "old": "AssertPathExists=%s",
    "new": "ConditionPathExists=%s",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: mounted from the 4TB disk",
      "cutover: borg asserts the marker",
      "cutover: cortex asserts the marker",
      "cutover: syncthing asserts the marker",
      "cutover: a second one is refused",
      "check: fails when not mounted",
      "check: passes on the 4TB tree"
    ]
  },
  {
    "break": "syncthing comes back before the sessions",
    "file": "bin/repos-move",
    "old": "  need_state writers=1\n",
    "new": "  need_state writers=1\n  unmask_syncthing\n",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the steps run in the documented order"
    ]
  },
  {
    "break": "resume does not know a finished move",
    "file": "bin/repos-move",
    "old": "none|restored|complete) log \"nothing to resume",
    "new": "none|restored) log \"nothing to resume",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: nothing to resume"
    ]
  },
  {
    "break": "verify never fails",
    "file": "bin/repos-move",
    "old": "[ \"$bad\" = 0 ] || { set_status \"FAILED verify",
    "new": "true || { set_status \"FAILED verify",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "verify: fails when the mode is not 0750",
      "verify: fails when the marker is gone",
      "verify: fails when a container is down",
      "verify: fails when borg is down",
      "verify: fails when the tree is not mounted"
    ]
  },
  {
    "break": "verify fails on containers without a restart policy",
    "file": "bin/repos-move",
    "old": "if [ \"$state\" = false ] && [ \"$policy\" = no ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "verify: a stopped container without a restart policy is a note"
    ]
  },
  {
    "break": "the check passes without a mount",
    "file": "bin/repos-move",
    "old": "if [ \"\\$source\" != '$LIVE_SOURCE' ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "check: fails on another directory, marker or not"
    ]
  },
  {
    "break": "the check passes without the marker",
    "file": "bin/repos-move",
    "old": "if [ ! -f '$LIVE/$MARKER_NAME' ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "check: fails without the marker"
    ]
  },
  {
    "break": "the alert uses the sender in the home directory",
    "file": "bin/repos-move",
    "old": "  '$LIB/ntfy-send' --title",
    "new": "  '$NTFY_SEND' --title",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "alert: sent with nothing mounted and no sender in the home directory"
    ]
  },
  {
    "break": "the proof compares size and time only",
    "file": "bin/repos-move",
    "old": "run rsync -aHAXnc -i --delete",
    "new": "run rsync -aHAXn -i --delete",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "planted content, same size and mtime: exit 1 in the proof",
      "planted content, same size and mtime: the log names the file",
      "planted content: the original tree is back",
      "planted content: not mounted, no premove, no immutable mountpoint",
      "planted content: fstab and crypttab as before",
      "planted content: no guard and no mask left",
      "planted content: everything runs again",
      "planted content: state"
    ]
  },
  {
    "break": "a store may break after preflight",
    "file": "bin/repos-move",
    "old": "grep -qzxF -- \"$name\" \"$known\"; }; then",
    "new": "true; }; then",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "a store that broke after preflight, same in both trees: exit 1",
      "broken store: the original tree is back",
      "broken store: not mounted, no premove, no immutable mountpoint",
      "broken store: fstab and crypttab as before",
      "broken store: no guard and no mask left",
      "broken store: everything runs again",
      "broken store: state"
    ]
  },
  {
    "break": "new repos are not noticed before the rename",
    "file": "bin/repos-move",
    "old": "[ \"$(count_stores \"$LIVE\")\" = \"$(cat -- \"$STATE_DIR/stores.count\")\" ] ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "a repo added after preflight: exit 1 before the rename"
    ]
  },
  {
    "break": "lsof is not asked before the rename",
    "file": "bin/repos-move",
    "old": "no_open_files \"$LIVE\" || die \"$LIVE is in use\"\n  need_disk_space",
    "new": "need_disk_space",
    "run": "bash bin/repos-move-test.sh busy",
    "tests": [
      "open file: exit 1 before the rename",
      "lsof that errors: exit 1 before the rename"
    ]
  },
  {
    "break": "an lsof error counts as no open files",
    "file": "bin/repos-move",
    "old": "if [ \"$rc\" != 0 ] || grep -qF -- \"$1\" \"$err\"; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh busy",
    "tests": [
      "lsof that errors: the original tree is back",
      "lsof that errors: not mounted, no premove, no immutable mountpoint",
      "lsof that errors: fstab and crypttab as before",
      "lsof that errors: no guard and no mask left",
      "lsof that errors: everything runs again",
      "lsof that errors: state",
      "lsof that cannot read the tree but exits 0: exit 1",
      "lsof that cannot read: the original tree is back",
      "lsof that cannot read: not mounted, no premove, no immutable mountpoint",
      "lsof that cannot read: fstab and crypttab as before",
      "lsof that cannot read: no guard and no mask left",
      "lsof that cannot read: everything runs again",
      "lsof that cannot read: state"
    ]
  },
  {
    "break": "restore leaves crypttab",
    "file": "bin/repos-move",
    "old": "attempt \"crypttab\" tab_undo crypttab \"$CRYPTTAB\"",
    "new": "attempt \"crypttab\" true",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 8, daemon-reload: fstab and crypttab as before",
      "step 8, mount: fstab and crypttab as before",
      "step 8, check: fstab and crypttab as before"
    ]
  },
  {
    "break": "restore leaves the marker on the copy",
    "file": "bin/repos-move",
    "old": "if [ \"${S[stranded]}\" = 0 ] && [ -e \"$DEST/$MARKER_NAME\" ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 8, mount: the marker is off the 4TB copy"
    ]
  },
  {
    "break": "a failure in step 9 restores without the work done since",
    "file": "bin/repos-move",
    "old": "[ \"${S[tree]}\" = premove ] || { [ \"${S[writers]}\" = 0 ] &&",
    "new": "true || { [ \"${S[writers]}\" = 0 ] &&",
    "run": "bash bin/repos-move-test.sh steps resume",
    "tests": [
      "step 9, cron: work done meanwhile is there",
      "step 9, cron: the replaced original is kept"
    ]
  },
  {
    "break": "originals are replaced, not kept",
    "file": "bin/repos-move",
    "old": "--delete --backup --backup-dir=\"$backup\" --exclude",
    "new": "--delete --exclude",
    "run": "bash bin/repos-move-test.sh steps rollback",
    "tests": [
      "rollback: replaced and deleted originals are kept",
      "kill during a rollback",
      "power loss during a rollback: the replaced original is kept"
    ]
  },
  {
    "break": "a signal ends the supervisor",
    "file": "bin/repos-move",
    "old": "trap parent_signal TERM HUP INT QUIT",
    "new": "trap - TERM HUP INT QUIT",
    "run": "bash bin/repos-move-test.sh signals",
    "tests": [
      "SIGTERM during the final copy: exit 1",
      "SIGTERM: the original tree is back",
      "SIGTERM: not mounted, no premove, no immutable mountpoint",
      "SIGTERM: no guard and no mask left",
      "SIGTERM: everything runs again",
      "SIGTERM: state",
      "SIGTERM during the rename and again during the restore: no guard and no mask left",
      "SIGTERM during the rename and again during the restore: everything runs again",
      "SIGTERM during the rename and again during the restore: state"
    ]
  },
  {
    "break": "restore stops at the first failure",
    "file": "bin/repos-move",
    "old": "bad=$((bad + 1)); return 1; }; }\n  log \"restore the",
    "new": "bad=$((bad + 1)); exit 1; }; }\n  log \"restore the",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "restore: goes on past the failure"
    ]
  },
  {
    "break": "restore hides its failures",
    "file": "bin/repos-move",
    "old": "[ \"$bad\" = 0 ] || { log \"ERROR the original is back, but",
    "new": "true || { log \"ERROR the original is back, but",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "restore: reports it",
      "resume after an incomplete restore: everything runs again"
    ]
  },
  {
    "break": "services start although the original is not back",
    "file": "bin/repos-move",
    "old": "    log \"ERROR the original is NOT back.",
    "new": "    unmask_syncthing; user_systemctl start syncthing.service; systemctl start cron.service; log \"ERROR the original is NOT back.",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "rename back fails: login works, syncthing, docker and cron stay down"
    ]
  },
  {
    "break": "the state names the copy only after the fstab edit",
    "file": "bin/repos-move",
    "old": "  need_state tree=4tb   # before fstab: from there on, a boot mounts the copy\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "kill after the fstab edit: the state already names the copy",
      "power loss after the fstab edit: work done after the boot survives",
      "kill in step 9: work survives"
    ]
  },
  {
    "break": "resume forgets that a boot may have started writers",
    "file": "bin/repos-move",
    "old": "[ \"${S[boot]}\" = \"$(boot_id)\" ] || need_state writers=1",
    "new": "true",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "power loss, failed resume: the original is back with the work"
    ]
  },
  {
    "break": "resume does not go forward",
    "file": "bin/repos-move",
    "old": "  move do_forward || return 1\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "kill after the fstab edit: resume finishes the move",
      "kill after the fstab edit: verify passes",
      "power loss after the fstab edit: resume finishes the move",
      "power loss after the fstab edit: verify passes",
      "kill in step 9: resume finishes the move",
      "kill in step 9: verify passes"
    ]
  },
  {
    "break": "resume does not restore",
    "file": "bin/repos-move",
    "old": "    restore_now \"OK resume:\"\n    return",
    "new": "    return",
    "run": "bash bin/repos-move-test.sh restore resume",
    "tests": [
      "rename back fails, resumed: the original tree is back",
      "rename back fails, resumed: no guard and no mask left",
      "rename back fails, resumed: everything runs again",
      "kill in step 3: no guard and no mask left",
      "kill in step 3: everything runs again",
      "kill after the rename: the original tree is back",
      "kill after the rename: not mounted, no premove, no immutable mountpoint",
      "kill after the rename: no guard and no mask left",
      "kill after the rename: everything runs again",
      "kill during a restore: no guard and no mask left",
      "kill during a restore: everything runs again"
    ]
  },
  {
    "break": "docker starts without the mount",
    "file": "bin/repos-move",
    "old": "docker.service.d) printf '[Unit]\\nRequires=repos-mounted.service\\n",
    "new": "docker.service.d) printf '[Unit]\\n",
    "run": "bash bin/repos-move-test.sh resume rollback",
    "tests": [
      "power loss in the proof: docker stays down, nothing is mounted"
    ]
  },
  {
    "break": "rollback does not check the free space",
    "file": "bin/repos-move",
    "old": "[ \"$free\" -ge $((bytes + ROLLBACK_HEADROOM)) ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback without room: aborts",
      "rollback without room: nothing written"
    ]
  },
  {
    "break": "the 4TB tree is not put back in service",
    "file": "bin/repos-move",
    "old": "if ( do_forward ); then",
    "new": "if true; then",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback without room: the 4TB tree is back in service",
      "rollback without room: verify passes",
      "rollback, proof fails: the 4TB tree is back in service"
    ]
  },
  {
    "break": "the marker is copied back",
    "file": "bin/repos-move",
    "old": "--backup --backup-dir=\"$backup\" --exclude=\"/$MARKER_NAME\" --",
    "new": "--backup --backup-dir=\"$backup\" --",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: exit 0, not mounted",
      "rollback: no marker in either tree",
      "rollback: crypttab, guards and services as before"
    ]
  },
  {
    "break": "rollback restores the whole old fstab",
    "file": "bin/repos-move",
    "old": "    \"${name}_without\" > \"$new\" || return 1",
    "new": "    cat \"$STATE_DIR/$name.orig\" > \"$new\" || return 1",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: an fstab edit made since survives"
    ]
  },
  {
    "break": "fstab still mounts the copy while it is copied back",
    "file": "bin/repos-move",
    "old": "  tab_undo fstab \"$FSTAB\" || die \"cannot edit $FSTAB\"\n  systemctl daemon-reload || die \"daemon-reload failed\"\n}",
    "new": "  :\n}",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "power loss during a rollback: nothing is mounted at boot, docker is down"
    ]
  },
  {
    "break": "a second rollback reuses the backup directory",
    "file": "bin/repos-move",
    "old": "while [ -e \"$dir\" ] && ! is_empty \"$dir\"; do",
    "new": "while false; do",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "second rollback: the first original is not overwritten"
    ]
  },
  {
    "break": "resume of a rollback goes forward",
    "file": "bin/repos-move",
    "old": "if [ \"${S[op]}\" = rollback ]; then\n    move do_rollback",
    "new": "if false; then\n    move do_rollback",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "power loss during a rollback: resume finishes it"
    ]
  },
  {
    "break": "no confirmation is asked",
    "file": "bin/repos-move",
    "old": "[ \"$answer\" = \"LOSE WORK\" ] ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy, not confirmed: nothing changes"
    ]
  },
  {
    "break": "the warning is gone",
    "file": "bin/repos-move",
    "old": "Work done under $LIVE since the cutover is LOST unless pushed.",
    "new": "",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: says that work is lost"
    ]
  },
  {
    "break": "--no-copy copies",
    "file": "bin/repos-move",
    "old": "move do_rollback_no_copy; else",
    "new": "move do_rollback; else",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: exit 0, the original as it was"
    ]
  },
  {
    "break": "seed overwrites the stranded tree",
    "file": "bin/repos-move",
    "old": "phase=done stranded=1",
    "new": "phase=done stranded=0",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: a later seed does not overwrite the newer 4TB tree"
    ]
  },
  {
    "break": "rollback ends without the restore",
    "file": "bin/repos-move",
    "old": "restore_now \"OK rollback:\"",
    "new": "load_state",
    "run": "bash bin/repos-move-test.sh no_copy rollback",
    "tests": [
      "rollback: a new repo came along",
      "rollback: a new file came along, a deleted file is gone",
      "rollback: the tree equals the 4TB tree",
      "no-copy: services run"
    ]
  },
  {
    "break": "two runs at once",
    "file": "bin/repos-move",
    "old": "flock -n 9 || refuse",
    "new": "true || refuse",
    "run": "bash bin/repos-move-test.sh lock",
    "tests": [
      "lock: a second run is refused"
    ]
  },
  {
    "break": "linked worktrees count as stores",
    "file": "bin/repos-move",
    "old": "-type d -name objects",
    "new": "-type d -name refs",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: counts each object store once"
    ]
  },
  {
    "break": "seed runs without a preflight",
    "file": "bin/repos-move",
    "old": "  need_original\n  need_preflight\n  need_disk\n",
    "new": "  need_original\n  need_disk\n",
    "run": "bash bin/repos-move-test.sh seed",
    "tests": [
      "seed: needs a preflight"
    ]
  },
  {
    "break": "a surviving cron child is ignored",
    "file": "bin/repos-move",
    "old": "until_true cgroup_empty \"system.slice/$unit\" || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh busy",
    "tests": [
      "a cron child that survives: exit 1 before the rename",
      "cron child: the original tree is back",
      "cron child: not mounted, no premove, no immutable mountpoint",
      "cron child: fstab and crypttab as before",
      "cron child: no guard and no mask left",
      "cron child: everything runs again",
      "cron child: state"
    ]
  },
  {
    "break": "a failure is not followed by a recovery",
    "file": "bin/repos-move",
    "old": "supervise \"$@\" || { recover; return 1; }",
    "new": "supervise \"$@\"",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "step 5, chattr: not mounted, no premove, no immutable mountpoint",
      "step 5, lsof: not mounted, no premove, no immutable mountpoint",
      "step 6, final copy: not mounted, no premove, no immutable mountpoint",
      "step 7, proof: not mounted, no premove, no immutable mountpoint",
      "step 8, daemon-reload: not mounted, no premove, no immutable mountpoint",
      "step 8, mount: not mounted, no premove, no immutable mountpoint",
      "SIGTERM during the rename and again during the restore: not mounted, no premove, no immutable mountpoint",
      "kill during a restore",
      "kill during a restore: not mounted, no premove, no immutable mountpoint"
    ]
  },
  {
    "break": "restore leaves the guards",
    "file": "bin/repos-move",
    "old": "attempt \"guards\" remove_guards",
    "new": "attempt \"guards\" true",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "step 5, chattr: exit 1, status says restored",
      "step 5, chattr: no guard and no mask left",
      "step 5, lsof: exit 1, status says restored",
      "step 5, lsof: no guard and no mask left",
      "step 6, final copy: exit 1, status says restored",
      "step 6, final copy: no guard and no mask left",
      "step 7, proof: exit 1, status says restored",
      "step 7, proof: no guard and no mask left",
      "step 8, daemon-reload: exit 1, status says restored",
      "step 8, daemon-reload: no guard and no mask left",
      "step 8, mount: exit 1, status says restored",
      "step 8, mount: no guard and no mask left",
      "resume after an incomplete restore: no guard and no mask left",
      "rename back fails: resume finishes"
    ]
  },
  {
    "break": "restore starts no system service",
    "file": "bin/repos-move",
    "old": "    for unit in \"${STARTED_LAST[@]}\"; do attempt \"start $unit\"",
    "new": "    for unit in; do attempt \"start $unit\"",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: everything runs again",
      "open file: everything runs again",
      "step 5, rename: everything runs again",
      "step 5, chattr: everything runs again",
      "step 5, lsof: everything runs again",
      "step 6, final copy: everything runs again",
      "step 7, proof: everything runs again",
      "step 8, daemon-reload: everything runs again",
      "step 8, mount: everything runs again"
    ]
  },
  {
    "break": "restore does not record that it is done",
    "file": "bin/repos-move",
    "old": "  set_state op=restored step=0",
    "new": "  : set_state op=restored step=0",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: state",
      "open file: state",
      "step 5, rename: state",
      "step 5, chattr: state",
      "step 5, lsof: state",
      "step 6, final copy: state",
      "step 7, proof: state",
      "step 8, daemon-reload: state",
      "step 8, mount: state",
      "rename back fails, resumed: state",
      "kill in step 3: state",
      "kill after the rename: state",
      "kill during a restore: state"
    ]
  },
  {
    "break": "undo rewrites an fstab it never changed",
    "file": "bin/repos-move",
    "old": "{ [ \"$name\" = fstab ] && grep -qxF -- \"$FSTAB_LINE\" \"$path\"; }; then",
    "new": "[ \"$name\" = fstab ]; then",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: fstab and crypttab as before",
      "open file: fstab and crypttab as before",
      "step 5, rename: fstab and crypttab as before",
      "step 5, chattr: fstab and crypttab as before",
      "step 5, lsof: fstab and crypttab as before",
      "step 6, final copy: fstab and crypttab as before",
      "step 7, proof: fstab and crypttab as before",
      "SIGTERM: fstab and crypttab as before",
      "SIGTERM during the rename and again during the restore: fstab and crypttab as before",
      "resume after an incomplete restore: fstab and crypttab as before",
      "rename back fails, resumed: fstab and crypttab as before",
      "kill in step 3: fstab and crypttab as before",
      "kill after the rename: fstab and crypttab as before",
      "kill during a restore: fstab and crypttab as before"
    ]
  },
  {
    "break": "step 2 writes into the original and beside it",
    "file": "bin/repos-move",
    "old": "  begin 2 \"stop cron, anacron and docker\"",
    "new": "  : > \"$LIVE/.x\"; mkdir \"$PREMOVE\"; begin 2 \"stop cron, anacron and docker\"",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: the original tree is back",
      "added repo: not mounted, no premove, no immutable mountpoint",
      "added repo: no guard and no mask left",
      "open file: the original tree is back",
      "open file: not mounted, no premove, no immutable mountpoint",
      "open file: no guard and no mask left",
      "step 5, rename: exit 1, status says restored",
      "step 5, rename: the original tree is back",
      "step 5, rename: not mounted, no premove, no immutable mountpoint",
      "step 5, rename: no guard and no mask left",
      "step 5, chattr: the original tree is back",
      "step 5, lsof: the original tree is back",
      "step 6, final copy: the original tree is back",
      "step 7, proof: the original tree is back",
      "step 8, daemon-reload: the original tree is back",
      "step 8, mount: the original tree is back",
      "SIGTERM during the rename and again during the restore: the original tree is back",
      "resume after an incomplete restore: the original tree is back",
      "rename back fails: status, premove intact",
      "kill in step 3: the original tree is back",
      "kill in step 3: not mounted, no premove, no immutable mountpoint",
      "kill during a restore: the original tree is back"
    ]
  },
  {
    "break": "the log does not name the step",
    "file": "bin/repos-move",
    "old": "log \"step $1: $2\"",
    "new": "log \"$2\"",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 5, rename: it was step 5",
      "step 5, chattr: it was step 5",
      "step 5, lsof: it was step 5",
      "step 6, final copy: it was step 6",
      "step 7, proof: it was step 7",
      "step 8, daemon-reload: it was step 8",
      "step 8, mount: it was step 8",
      "step 8, check: it was step 8",
      "step 9, cron: it was step 9",
      "step 9, sessions: it was step 9"
    ]
  },
  {
    "break": "services start on the empty mountpoint",
    "file": "bin/repos-move",
    "old": "  chattr +i -- \"$LIVE\" || die",
    "new": "  unmask_syncthing; remove_guards; unmask_user_manager; systemctl start user@1000.service; chattr +i -- \"$LIVE\" || die",
    "run": "bash bin/repos-move-test.sh signals",
    "tests": [
      "all cases: syncthing never started without the vault"
    ]
  },
  {
    "break": "the script unmounts a path of its own choice",
    "file": "bin/repos-move",
    "old": "umount -- \"$LIVE\" >>",
    "new": "umount -- \"/nonexistent$LIVE\" >>",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 8, check: exit 1, status says restored",
      "step 8, check: the original tree is back",
      "step 8, check: not mounted, no premove, no immutable mountpoint",
      "step 8, check: no guard and no mask left",
      "step 8, check: everything runs again",
      "step 8, check: state",
      "after a restore, seed and cutover work",
      "step 9, cron: exit 1, status says restored",
      "step 9, cron: the original directory is back",
      "step 9, cron: no marker, no guard, fstab as before",
      "step 9, cron: everything runs again",
      "step 9, sessions: exit 1, status says restored",
      "step 9, sessions: everything runs again",
      "all cases: no stub was called for a path outside the scratch root"
    ]
  },
  {
    "break": "the state names the copy from step 5 on",
    "file": "bin/repos-move",
    "old": "  begin 5 \"set the original aside\"",
    "new": "  need_state tree=4tb; begin 5 \"set the original aside\"",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "kill after the rename: the state names the original",
      "kill in the final copy: the original tree is back",
      "kill in the final copy: not mounted, no premove, no immutable mountpoint",
      "kill in the final copy: fstab and crypttab as before",
      "kill in the final copy: no guard and no mask left",
      "kill in the final copy: everything runs again",
      "kill in the final copy: state",
      "power loss in the proof: the original tree is back",
      "power loss in the proof: not mounted, no premove, no immutable mountpoint",
      "power loss in the proof: fstab and crypttab as before",
      "power loss in the proof: no guard and no mask left",
      "power loss in the proof: everything runs again",
      "power loss in the proof: state"
    ]
  },
  {
    "break": "a borg that does not start undoes the move",
    "file": "bin/repos-move",
    "old": "|| user_is_active syncthing.service || die \"cannot start syncthing\"",
    "new": "|| die \"cannot start syncthing\"",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, borg does not start: logged, the move stays"
    ]
  },
  {
    "break": "the mounted tree gets another mode",
    "file": "bin/repos-move",
    "old": "  start_containers\n  need_state op=complete",
    "new": "  chmod 0755 \"$LIVE\"; start_containers\n  need_state op=complete",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: mode 0750 on the mounted tree",
      "verify: exit 0 after the cutover"
    ]
  },
  {
    "break": "a restore leaves a premove behind",
    "file": "bin/repos-move",
    "old": "  attempt \"crypttab\" tab_undo crypttab \"$CRYPTTAB\"",
    "new": "  mkdir \"$PREMOVE\"; attempt \"crypttab\" tab_undo crypttab \"$CRYPTTAB\"",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "resume after an incomplete restore: not mounted, no premove, no immutable mountpoint",
      "resume after an incomplete restore: state",
      "rename back fails, resumed: not mounted, no premove, no immutable mountpoint"
    ]
  }
]
```

## Phase 3: audit fixes
The implementation audit found defects in recoveries that fail themselves and in `rollback --no-copy`. Items 1 to 17 and 20 were confirmed in the source and fixed here. None was wrong. This section corrects two entries above: a service that does not start no longer undoes the move, and `mirror=stale` is gone.
### Design decisions
- `syncthing=held` in the state file: `rollback --no-copy` writes it before it stops anything, with `stranded=1` and `copy=no`. The global mask stays, also across a reboot. Every restore keeps it, `preflight` and `cutover` refuse while it is masked, and only my own `unmask` ends it. The status names the command.
- `allow_login`: the one place that starts anything after a failed recovery. It starts `user@1000` only, and with the 4TB tree mounted it writes `writers=1` first. If that write fails, nothing starts. The failed restore, the failed way forward and the failed `--no-copy` all use it.
- `fstab_awk` reads `fstab` by its fields. A line with other spacing or options is still this script's line. A restore fails while any active entry has `repos` as its target, before `tree=premove` is written. `rollback` refuses another entry before it stops anything.
- `op=degraded`: the move is done, a service did not start. `resume` starts what is missing, `verify` fails until then, and a rollback is possible.
- `mirror=partial` is cleared only by a proven copy or a finished restore.
- A failed `--no-copy` does not turn back to the 4TB tree: that disk was given up on. `resume` goes on with it.
- `ignore_hangup`: once `--no-copy` is confirmed or resumed, a closing terminal does not stop it.
- A rollback adds what runs now to the lists of the cutover instead of replacing them.
- Files that a boot created at `repos` between the rename and the immutable mountpoint are renamed to `repos.stray.N` and named in the status.
- The page cache is dropped before the checksum proof, so it reads the disk.
### Deviations
- The step 9 rule now covers `user@1000`, `borg`, `cortex` and `syncthing` like `docker` and `cron`: one rule for all services. A container that does not start is logged only, and `verify` checks it.
- `verify` treats a stopped container with no restart policy as a note, not a failure: a boot does not start such a container today either. This was missing above.
- The rollback copy uses `-c`, which the doc's command did not. It is in the doc now.
- Found while looking for the same kind of defect:
  - A restore started `syncthing` without checking `.stfolder`. It stays masked now, and the restore counts as incomplete.
  - A source that `find` could not read counted as "not empty", and a 4TB tree with only the marker counted as content. Both are refused.
  - The checks before `rsync` ran before the rollback dry run only. They run again before the copy that deletes.
  - The test left its namespace running when `timeout` killed it. It ends with the test now.
### Tradeoffs
- Lists of the cutover plus what runs now vs only one of them: a service I stopped on purpose since the cutover starts again after a rollback. The other way, a boot without the disk loses them all.
- 8 KiB per file in the space check vs exact block counts: it asks for more than needed on a rollback with very many files.
- Accepted limits, left as the audit deferred them:
  - `repos-mounted.service` stays active after a later unmount, so a `docker` restart at run time is not blocked. The immutable mountpoint still stops writes to root.
  - `sweep-repos` does not see a bind mount below its `DEST`. None exists now.
  - The inventory shows some failed git queries as `unknown` or zero. It is a report, not a gate.
### Open questions
- Not exercised by any test, on top of the list above: a real terminal closing under `systemd-run --pty`, `drop_caches` as real root, and the recovery commands typed by hand from the doc.
### Tests proven to fail

```bite
[
  {
    "break": "anyone may run without a test root",
    "file": "bin/repos-move",
    "old": "[ -n \"$T\" ] || refuse \"must run as root\"",
    "new": "[ -n \"$T\" ] || exit 0",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: no test root and not root: refused"
    ]
  },
  {
    "break": "any directory is a test root",
    "file": "bin/repos-move",
    "old": "[ \"$T\" != / ] && [ -f \"$T/.repos-move-test-root\" ] || refuse \"not a marked test root: $T\"",
    "new": ": \"$T\"",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: a directory without the mark: refused",
      "guard: / as the test root: refused"
    ]
  },
  {
    "break": "a missing stub is not noticed",
    "file": "bin/repos-move",
    "old": "[ \"$path\" = \"$T/bin/$name\" ] || refuse",
    "new": "[ -n \"$path\" ] || refuse",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: a system command without a stub: refused"
    ]
  },
  {
    "break": "a path may leave the test root",
    "file": "bin/repos-move",
    "old": "*) refuse \"test path leaves the test root: $path\" ;;",
    "new": "*) ;;",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: a path that leaves the test root: refused"
    ]
  },
  {
    "break": "real root accepts test variables",
    "file": "bin/repos-move",
    "old": "REPOS_MOVE_*) refuse \"$name is set: test settings are refused for root\" ;;",
    "new": "REPOS_MOVE_*) ;;",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: real root refuses a test variable"
    ]
  },
  {
    "break": "real root keeps the caller's environment",
    "file": "bin/repos-move",
    "old": "*) export -n \"${name?}\" ;;",
    "new": "*) ;;",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: real root takes the real paths, a fixed PATH and no other variable"
    ]
  },
  {
    "break": "the fstab line loses nofail",
    "file": "bin/repos-move",
    "old": "none bind,nofail,x-systemd",
    "new": "none bind,x-systemd",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: the fstab line is the documented one"
    ]
  },
  {
    "break": "cutover may run inside the session it ends",
    "file": "bin/repos-move",
    "old": "    */user.slice/*) refuse",
    "new": "    */no.slice/*) refuse",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: cutover from a user session: refused"
    ]
  },
  {
    "break": "the script does not end with the call of main",
    "file": "bin/repos-move",
    "old": "\nmain \"$@\"\n",
    "new": "\nmain \"$@\"\n:\n",
    "run": "bash bin/repos-move-test.sh safety",
    "tests": [
      "guard: the last line is the call of main"
    ]
  },
  {
    "break": "the mode is not set",
    "file": "bin/repos-move",
    "old": "chmod 0750 -- \"$LIVE\" && [ \"$(stat -c %a -- \"$LIVE\")\" = 750 ] ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh preflight cutover",
    "tests": [
      "preflight: mode 0750"
    ]
  },
  {
    "break": "preflight writes into the tree",
    "file": "bin/repos-move",
    "old": "  chmod 0750 -- \"$LIVE\" && [",
    "new": "  : > \"$LIVE/.preflight\"; chmod 0750 -- \"$LIVE\" && [",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: changes nothing else in the tree"
    ]
  },
  {
    "break": "git runs what the repo config names",
    "file": "bin/repos-move",
    "old": "git -c core.fsmonitor=false",
    "new": "git -c core.bare=false",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: runs no program from a repo config"
    ]
  },
  {
    "break": "the inventory names no working tree",
    "file": "bin/repos-move",
    "old": "    printf 'worktree dirty=%s",
    "new": "    printf 'wt dirty=%s",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: inventory of a dirty clone",
      "preflight: inventory of its linked worktree"
    ]
  },
  {
    "break": "the inventory sees no stash",
    "file": "bin/repos-move",
    "old": "if owner_git -- --git-dir=\"$store\" show-ref -q --verify refs/stash",
    "new": "if false && owner_git -- --git-dir=\"$store\" show-ref -q --verify refs/stash",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: inventory of a stash"
    ]
  },
  {
    "break": "a bare container counts as a working tree",
    "file": "bin/repos-move",
    "old": "rev-parse --is-inside-work-tree 2>/dev/null)\" != true ]",
    "new": "rev-parse --is-inside-work-tree 2>/dev/null)\" = nothing ]",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: exit 0",
      "preflight: a bare container is no working tree"
    ]
  },
  {
    "break": "an empty .git file counts as a repo",
    "file": "bin/repos-move",
    "old": "if { [ -f \"$entry\" ] && [ ! -s \"$entry\" ]; } ||",
    "new": "if false ||",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: an empty .git file is no repo"
    ]
  },
  {
    "break": "preflight does not record the broken stores",
    "file": "bin/repos-move",
    "old": "printf '%s\\0' \"$name\" >> \"$known.new\" ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: names the store that already fails git fsck"
    ]
  },
  {
    "break": "a refused repo is ignored",
    "file": "bin/repos-move",
    "old": "  log \"inventory: $out\"\n  [ \"$refused\" = 0 ]",
    "new": "  log \"inventory: $out\"\n  true",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, git refuses a repo: refused"
    ]
  },
  {
    "break": "a failing disk is ignored",
    "file": "bin/repos-move",
    "old": "report=\"$(smartctl -H \"$disk\" 2>&1)\" && grep",
    "new": "report=\"$(smartctl -H \"$disk\" 2>&1)\"; true || grep",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, SMART failure: refused"
    ]
  },
  {
    "break": "the 40G headroom is gone",
    "file": "bin/repos-move",
    "old": "[ $((free + copied)) -ge $((size + HEADROOM)) ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, no room for tree plus 40G: refused"
    ]
  },
  {
    "break": "the 4TB mount is not checked",
    "file": "bin/repos-move",
    "old": "[ \"$(mount_source \"$DISK\")\" = \"$DISK_DEVICE\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight seed",
    "tests": [
      "preflight, disk not mounted: refused",
      "seed, unmounted destination: aborts, writes nothing"
    ]
  },
  {
    "break": "a marker in the source is accepted",
    "file": "bin/repos-move",
    "old": "[ ! -e \"$LIVE/$MARKER_NAME\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, a marker in the source: refused"
    ]
  },
  {
    "break": "an old premove is accepted",
    "file": "bin/repos-move",
    "old": "[ ! -e \"$PREMOVE\" ] && [ ! -L \"$PREMOVE\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, an old premove: refused"
    ]
  },
  {
    "break": "any destination is taken over",
    "file": "bin/repos-move",
    "old": "real_directory \"$DEST\" && is_empty \"$DEST\" || die \"$DEST exists",
    "new": "true || die \"$DEST exists",
    "run": "bash bin/repos-move-test.sh seed",
    "tests": [
      "seed, unmarked destination: aborts, writes nothing",
      "seed, another directory at the marked path: aborts"
    ]
  },
  {
    "break": "seed deletes",
    "file": "bin/repos-move",
    "old": "run rsync -aHAX --numeric-ids -- \"$LIVE/\"",
    "new": "run rsync -aHAX --delete --numeric-ids -- \"$LIVE/\"",
    "run": "bash bin/repos-move-test.sh seed",
    "tests": [
      "seed: does not delete"
    ]
  },
  {
    "break": "the final copy does not delete",
    "file": "bin/repos-move",
    "old": "run rsync -aHAX --numeric-ids --delete -- \"$PREMOVE/\"",
    "new": "run rsync -aHAX --numeric-ids -- \"$PREMOVE/\"",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: mounted from the 4TB disk",
      "cutover: a file that is not in the source is gone from the copy",
      "cutover: a second one is refused",
      "check: fails when not mounted",
      "check: passes on the 4TB tree"
    ]
  },
  {
    "break": "the marker also lands in the original",
    "file": "bin/repos-move",
    "old": "  need_state tree=4tb   # before",
    "new": "  touch \"$PREMOVE/$MARKER_NAME\"; need_state tree=4tb   # before",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the original is untouched at premove",
      "cutover: marker on the 4TB tree only"
    ]
  },
  {
    "break": "the mountpoint stays mutable",
    "file": "bin/repos-move",
    "old": "chattr +i -- \"$LIVE\" || die \"cannot make the mountpoint immutable\"\n  [[ \"$(lsattr -d -- \"$LIVE\")\" =~ ^[^\\ ]*i ]] || die \"the mountpoint is not immutable\"",
    "new": ":",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the empty mountpoint is immutable"
    ]
  },
  {
    "break": "the fstab line is added twice",
    "file": "bin/repos-move",
    "old": "if (!found) print line",
    "new": "if (!found) { print line; print line }",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: fstab gains exactly one line"
    ]
  },
  {
    "break": "every crypttab line gets nofail",
    "file": "bin/repos-move",
    "old": "    $1 == \"4tb\" {\n      entries++",
    "new": "    $1 != \"\" {\n      if ($1 == \"4tb\") entries++",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: crypttab gains nofail on the 4tb line only"
    ]
  },
  {
    "break": "the runtime mask stays",
    "file": "bin/repos-move",
    "old": "unmask_user_manager() { systemctl",
    "new": "unmask_user_manager() { : systemctl",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: exit 0",
      "cutover: everything runs again",
      "cutover: no mask left, every guard is a real file"
    ]
  },
  {
    "break": "docker only wants the mount",
    "file": "bin/repos-move",
    "old": "printf '[Unit]\\nRequires=",
    "new": "printf '[Unit]\\nWants=",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: docker requires the mount"
    ]
  },
  {
    "break": "sessions and cron require the mount",
    "file": "bin/repos-move",
    "old": "user@*|cron.service.d) printf '[Unit]\\nWants=",
    "new": "user@*|cron.service.d) printf '[Unit]\\nRequires=",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: user@1000 only wants the mount",
      "cutover: cron only wants the mount"
    ]
  },
  {
    "break": "user units have a condition, not an assertion",
    "file": "bin/repos-move",
    "old": "AssertPathExists=%s",
    "new": "ConditionPathExists=%s",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: borg asserts the marker",
      "cutover: cortex asserts the marker",
      "cutover: syncthing asserts the marker"
    ]
  },
  {
    "break": "syncthing comes back before the sessions",
    "file": "bin/repos-move",
    "old": "  need_state writers=1\n",
    "new": "  need_state writers=1\n  unmask_syncthing\n",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the steps run in the documented order"
    ]
  },
  {
    "break": "resume does not know a finished move",
    "file": "bin/repos-move",
    "old": "none|restored|complete) log \"nothing to resume",
    "new": "none|restored) log \"nothing to resume",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: nothing to resume"
    ]
  },
  {
    "break": "verify never fails",
    "file": "bin/repos-move",
    "old": "[ \"$bad\" = 0 ] || { set_status \"FAILED verify",
    "new": "true || { set_status \"FAILED verify",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "verify: fails when the mode is not 0750",
      "verify: fails when the marker is gone",
      "verify: fails when a container is down",
      "verify: fails when borg is down",
      "verify: fails when the tree is not mounted"
    ]
  },
  {
    "break": "verify fails on containers without a restart policy",
    "file": "bin/repos-move",
    "old": "if [ \"$state\" = false ] && [ \"$policy\" = no ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "verify: a stopped container without a restart policy is a note"
    ]
  },
  {
    "break": "the check passes without a mount",
    "file": "bin/repos-move",
    "old": "if [ \"\\$source\" != '$LIVE_SOURCE' ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "check: fails on another directory, marker or not"
    ]
  },
  {
    "break": "the check passes without the marker",
    "file": "bin/repos-move",
    "old": "if [ ! -f '$LIVE/$MARKER_NAME' ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "check: fails without the marker"
    ]
  },
  {
    "break": "the alert uses the sender in the home directory",
    "file": "bin/repos-move",
    "old": "  '$LIB/ntfy-send' --title",
    "new": "  '$NTFY_SEND' --title",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "alert: sent with nothing mounted and no sender in the home directory"
    ]
  },
  {
    "break": "the proof compares size and time only",
    "file": "bin/repos-move",
    "old": "run rsync -aHAXnc -i --delete",
    "new": "run rsync -aHAXn -i --delete",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "planted content, same size and mtime: exit 1 in the proof",
      "planted content, same size and mtime: the log names the file",
      "planted content: the original tree is back",
      "planted content: not mounted, no premove, no immutable mountpoint",
      "planted content: fstab and crypttab as before",
      "planted content: no guard and no mask left",
      "planted content: everything runs again",
      "planted content: state"
    ]
  },
  {
    "break": "a store may break after preflight",
    "file": "bin/repos-move",
    "old": "grep -qzxF -- \"$name\" \"$known\"; }; then",
    "new": "true; }; then",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "a store that broke after preflight, same in both trees: exit 1",
      "broken store: the original tree is back",
      "broken store: not mounted, no premove, no immutable mountpoint",
      "broken store: fstab and crypttab as before",
      "broken store: no guard and no mask left",
      "broken store: everything runs again",
      "broken store: state"
    ]
  },
  {
    "break": "new repos are not noticed before the rename",
    "file": "bin/repos-move",
    "old": "[ \"$(count_stores \"$LIVE\")\" = \"$(cat -- \"$STATE_DIR/stores.count\")\" ] ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "a repo added after preflight: exit 1 before the rename"
    ]
  },
  {
    "break": "lsof is not asked before the rename",
    "file": "bin/repos-move",
    "old": "no_open_files \"$LIVE\" || die \"$LIVE is in use\"\n  need_disk_space",
    "new": "need_disk_space",
    "run": "bash bin/repos-move-test.sh busy",
    "tests": [
      "open file: exit 1 before the rename",
      "lsof that errors: exit 1 before the rename"
    ]
  },
  {
    "break": "an lsof error counts as no open files",
    "file": "bin/repos-move",
    "old": "if [ \"$rc\" != 0 ] || grep -qF -- \"$1\" \"$err\"; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh busy",
    "tests": [
      "lsof that errors: the original tree is back",
      "lsof that errors: not mounted, no premove, no immutable mountpoint",
      "lsof that errors: fstab and crypttab as before",
      "lsof that errors: no guard and no mask left",
      "lsof that errors: everything runs again",
      "lsof that errors: state",
      "lsof that cannot read the tree but exits 0: exit 1",
      "lsof that cannot read: the original tree is back",
      "lsof that cannot read: not mounted, no premove, no immutable mountpoint",
      "lsof that cannot read: fstab and crypttab as before",
      "lsof that cannot read: no guard and no mask left",
      "lsof that cannot read: everything runs again",
      "lsof that cannot read: state"
    ]
  },
  {
    "break": "restore leaves crypttab",
    "file": "bin/repos-move",
    "old": "attempt \"crypttab\" tab_undo crypttab \"$CRYPTTAB\"",
    "new": "attempt \"crypttab\" true",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 8, daemon-reload: fstab and crypttab as before",
      "step 8, mount: fstab and crypttab as before",
      "step 8, check: fstab and crypttab as before"
    ]
  },
  {
    "break": "restore leaves the marker on the copy",
    "file": "bin/repos-move",
    "old": "if [ \"${S[stranded]}\" = 0 ] && [ -e \"$DEST/$MARKER_NAME\" ]; then",
    "new": "if false; then",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 8, mount: the marker is off the 4TB copy"
    ]
  },
  {
    "break": "a failure in step 9 restores without the work done since",
    "file": "bin/repos-move",
    "old": "[ \"${S[tree]}\" = premove ] || { [ \"${S[writers]}\" = 0 ] &&",
    "new": "true || { [ \"${S[writers]}\" = 0 ] &&",
    "run": "bash bin/repos-move-test.sh steps resume",
    "tests": [
      "step 9, vault: work done meanwhile is there",
      "step 9, vault: the replaced original is kept"
    ]
  },
  {
    "break": "originals are replaced, not kept",
    "file": "bin/repos-move",
    "old": "--delete --backup --backup-dir=\"$backup\" --exclude",
    "new": "--delete --exclude",
    "run": "bash bin/repos-move-test.sh steps rollback",
    "tests": [
      "rollback: replaced and deleted originals are kept",
      "rollback and recovery fail: resume puts the 4TB tree back in service",
      "kill during a rollback",
      "power loss during a rollback: the replaced original is kept"
    ]
  },
  {
    "break": "a signal ends the supervisor",
    "file": "bin/repos-move",
    "old": "trap parent_signal TERM HUP INT QUIT",
    "new": "trap - TERM HUP INT QUIT",
    "run": "bash bin/repos-move-test.sh signals",
    "tests": [
      "SIGTERM during the final copy: exit 1",
      "SIGTERM: the original tree is back",
      "SIGTERM: not mounted, no premove, no immutable mountpoint",
      "SIGTERM: no guard and no mask left",
      "SIGTERM: everything runs again",
      "SIGTERM: state",
      "SIGTERM during the rename and again during the restore: no guard and no mask left",
      "SIGTERM during the rename and again during the restore: everything runs again",
      "SIGTERM during the rename and again during the restore: state"
    ]
  },
  {
    "break": "restore stops at the first failure",
    "file": "bin/repos-move",
    "old": "bad=$((bad + 1)); return 1; }; }\n  log \"restore the",
    "new": "bad=$((bad + 1)); exit 1; }; }\n  log \"restore the",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "restore: goes on past the failure"
    ]
  },
  {
    "break": "restore hides its failures",
    "file": "bin/repos-move",
    "old": "[ \"$bad\" = 0 ] || { log \"ERROR the original is back, but",
    "new": "true || { log \"ERROR the original is back, but",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "restore: reports it",
      "resume after an incomplete restore: everything runs again"
    ]
  },
  {
    "break": "services start although the original is not back",
    "file": "bin/repos-move",
    "old": "    log \"ERROR the original is NOT back.",
    "new": "    unmask_syncthing; user_systemctl start syncthing.service; systemctl start cron.service; log \"ERROR the original is NOT back.",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "rename back fails: login works, syncthing, docker and cron stay down"
    ]
  },
  {
    "break": "the state names the copy only after the fstab edit",
    "file": "bin/repos-move",
    "old": "  need_state tree=4tb   # before fstab: from there on, a boot mounts the copy\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "kill after the fstab edit: the state already names the copy",
      "power loss after the fstab edit: work done after the boot survives",
      "kill in step 9: work survives"
    ]
  },
  {
    "break": "resume forgets that a boot may have started writers",
    "file": "bin/repos-move",
    "old": "[ \"${S[boot]}\" = \"$(boot_id)\" ] || need_state writers=1",
    "new": "true",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "power loss, failed resume: the original is back with the work"
    ]
  },
  {
    "break": "resume does not go forward",
    "file": "bin/repos-move",
    "old": "  move do_forward || return 1\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "kill after the fstab edit: resume finishes the move",
      "kill after the fstab edit: verify passes",
      "power loss after the fstab edit: resume finishes the move",
      "power loss after the fstab edit: verify passes",
      "kill in step 9: resume finishes the move",
      "kill in step 9: verify passes"
    ]
  },
  {
    "break": "resume does not restore",
    "file": "bin/repos-move",
    "old": "    restore_now \"OK resume:\"\n    return",
    "new": "    return",
    "run": "bash bin/repos-move-test.sh restore resume",
    "tests": [
      "rename back fails, resumed: the original tree is back",
      "rename back fails, resumed: no guard and no mask left",
      "kill in step 3: no guard and no mask left",
      "kill after the rename: the original tree is back",
      "kill after the rename: not mounted, no premove, no immutable mountpoint",
      "kill after the rename: no guard and no mask left",
      "kill during a restore: no guard and no mask left"
    ]
  },
  {
    "break": "docker starts without the mount",
    "file": "bin/repos-move",
    "old": "docker.service.d) printf '[Unit]\\nRequires=repos-mounted.service\\n",
    "new": "docker.service.d) printf '[Unit]\\n",
    "run": "bash bin/repos-move-test.sh resume rollback",
    "tests": [
      "power loss in the proof: docker stays down, nothing is mounted"
    ]
  },
  {
    "break": "the marker is copied back",
    "file": "bin/repos-move",
    "old": "--backup --backup-dir=\"$backup\" --exclude=\"/$MARKER_NAME\" --",
    "new": "--backup --backup-dir=\"$backup\" --",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: exit 0, not mounted",
      "rollback: no marker in either tree",
      "rollback: crypttab, guards and services as before"
    ]
  },
  {
    "break": "rollback restores the whole old fstab",
    "file": "bin/repos-move",
    "old": "    \"${name}_without\" > \"$new\" || return 1",
    "new": "    cat \"$STATE_DIR/$name.orig\" > \"$new\" || return 1",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: an fstab edit made since survives"
    ]
  },
  {
    "break": "resume of a rollback goes forward",
    "file": "bin/repos-move",
    "old": "if [ \"${S[op]}\" = rollback ]; then\n    move do_rollback",
    "new": "if false; then\n    move do_rollback",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "power loss during a rollback: resume finishes it"
    ]
  },
  {
    "break": "no confirmation is asked",
    "file": "bin/repos-move",
    "old": "[ \"$answer\" = \"LOSE WORK\" ] ||",
    "new": "true ||",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy, not confirmed: nothing changes"
    ]
  },
  {
    "break": "the warning is gone",
    "file": "bin/repos-move",
    "old": "Work done under $LIVE since the cutover is LOST unless pushed.",
    "new": "",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: says that work is lost"
    ]
  },
  {
    "break": "--no-copy copies",
    "file": "bin/repos-move",
    "old": "move do_rollback_no_copy; else",
    "new": "move do_rollback; else",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: exit 0, the original as it was"
    ]
  },
  {
    "break": "rollback ends without the restore",
    "file": "bin/repos-move",
    "old": "restore_now \"OK rollback:\"",
    "new": "load_state",
    "run": "bash bin/repos-move-test.sh no_copy rollback",
    "tests": [
      "rollback: a new repo came along",
      "rollback: a new file came along, a deleted file is gone",
      "rollback: the tree equals the 4TB tree"
    ]
  },
  {
    "break": "two runs at once",
    "file": "bin/repos-move",
    "old": "flock -n 9 || refuse",
    "new": "true || refuse",
    "run": "bash bin/repos-move-test.sh lock",
    "tests": [
      "lock: a second run is refused"
    ]
  },
  {
    "break": "linked worktrees count as stores",
    "file": "bin/repos-move",
    "old": "-type d -name objects",
    "new": "-type d -name refs",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight: counts each object store once"
    ]
  },
  {
    "break": "seed runs without a preflight",
    "file": "bin/repos-move",
    "old": "  need_original\n  need_preflight\n  need_disk\n",
    "new": "  need_original\n  need_disk\n",
    "run": "bash bin/repos-move-test.sh seed",
    "tests": [
      "seed: needs a preflight"
    ]
  },
  {
    "break": "a surviving cron child is ignored",
    "file": "bin/repos-move",
    "old": "until_true cgroup_empty \"system.slice/$unit\" || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh busy",
    "tests": [
      "a cron child that survives: exit 1 before the rename",
      "cron child: the original tree is back",
      "cron child: not mounted, no premove, no immutable mountpoint",
      "cron child: fstab and crypttab as before",
      "cron child: no guard and no mask left",
      "cron child: everything runs again",
      "cron child: state"
    ]
  },
  {
    "break": "a failure is not followed by a recovery",
    "file": "bin/repos-move",
    "old": "supervise \"$@\" || { recover; return 1; }",
    "new": "supervise \"$@\"",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "step 5, chattr: not mounted, no premove, no immutable mountpoint",
      "step 5, lsof: not mounted, no premove, no immutable mountpoint",
      "step 6, final copy: not mounted, no premove, no immutable mountpoint",
      "step 7, proof: not mounted, no premove, no immutable mountpoint",
      "step 8, daemon-reload: not mounted, no premove, no immutable mountpoint",
      "step 8, mount: not mounted, no premove, no immutable mountpoint",
      "SIGTERM during the rename and again during the restore: not mounted, no premove, no immutable mountpoint",
      "kill during a restore",
      "kill during a restore: not mounted, no premove, no immutable mountpoint"
    ]
  },
  {
    "break": "restore leaves the guards",
    "file": "bin/repos-move",
    "old": "attempt \"guards\" remove_guards",
    "new": "attempt \"guards\" true",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "step 5, chattr: exit 1, status says restored",
      "step 5, chattr: no guard and no mask left",
      "step 5, lsof: exit 1, status says restored",
      "step 5, lsof: no guard and no mask left",
      "step 6, final copy: exit 1, status says restored",
      "step 6, final copy: no guard and no mask left",
      "step 7, proof: exit 1, status says restored",
      "step 7, proof: no guard and no mask left",
      "step 8, daemon-reload: exit 1, status says restored",
      "step 8, daemon-reload: no guard and no mask left",
      "step 8, mount: exit 1, status says restored",
      "step 8, mount: no guard and no mask left",
      "resume after an incomplete restore: no guard and no mask left",
      "rename back fails: resume finishes"
    ]
  },
  {
    "break": "restore starts no system service",
    "file": "bin/repos-move",
    "old": "    for unit in \"${STARTED_LAST[@]}\"; do attempt \"start $unit\"",
    "new": "    for unit in; do attempt \"start $unit\"",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: everything runs again",
      "open file: everything runs again",
      "step 5, rename: everything runs again",
      "step 5, chattr: everything runs again",
      "step 5, lsof: everything runs again",
      "step 6, final copy: everything runs again",
      "step 7, proof: everything runs again",
      "step 8, daemon-reload: everything runs again",
      "step 8, mount: everything runs again",
      "rename back fails, resumed: everything runs again",
      "kill in step 3: everything runs again",
      "kill after the rename: everything runs again",
      "kill during a restore: everything runs again"
    ]
  },
  {
    "break": "restore does not record that it is done",
    "file": "bin/repos-move",
    "old": "  set_state op=restored step=0",
    "new": "  : set_state op=restored step=0",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: state",
      "open file: state",
      "step 5, rename: state",
      "step 5, chattr: state",
      "step 5, lsof: state",
      "step 6, final copy: state",
      "step 7, proof: state",
      "step 8, daemon-reload: state",
      "step 8, mount: state",
      "rename back fails, resumed: state",
      "kill in step 3: state",
      "kill after the rename: state",
      "kill during a restore: state"
    ]
  },
  {
    "break": "step 2 writes into the original and beside it",
    "file": "bin/repos-move",
    "old": "  begin 2 \"stop cron, anacron and docker\"",
    "new": "  : > \"$LIVE/.x\"; mkdir \"$PREMOVE\"; begin 2 \"stop cron, anacron and docker\"",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: the original tree is back",
      "added repo: not mounted, no premove, no immutable mountpoint",
      "added repo: no guard and no mask left",
      "open file: the original tree is back",
      "open file: not mounted, no premove, no immutable mountpoint",
      "open file: no guard and no mask left",
      "step 5, rename: exit 1, status says restored",
      "step 5, rename: the original tree is back",
      "step 5, rename: not mounted, no premove, no immutable mountpoint",
      "step 5, rename: no guard and no mask left",
      "step 5, chattr: the original tree is back",
      "step 5, lsof: the original tree is back",
      "step 6, final copy: the original tree is back",
      "step 7, proof: the original tree is back",
      "step 8, daemon-reload: the original tree is back",
      "step 8, mount: the original tree is back",
      "SIGTERM during the rename and again during the restore: the original tree is back",
      "resume after an incomplete restore: the original tree is back",
      "rename back fails: status, premove intact",
      "kill in step 3: the original tree is back",
      "kill in step 3: not mounted, no premove, no immutable mountpoint",
      "kill during a restore: the original tree is back"
    ]
  },
  {
    "break": "the log does not name the step",
    "file": "bin/repos-move",
    "old": "log \"step $1: $2\"",
    "new": "log \"$2\"",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 5, rename: it was step 5",
      "step 5, chattr: it was step 5",
      "step 5, lsof: it was step 5",
      "step 6, final copy: it was step 6",
      "step 7, proof: it was step 7",
      "step 8, daemon-reload: it was step 8",
      "step 8, mount: it was step 8",
      "step 8, check: it was step 8",
      "step 9, vault: it was step 9"
    ]
  },
  {
    "break": "services start on the empty mountpoint",
    "file": "bin/repos-move",
    "old": "  chattr +i -- \"$LIVE\" || die",
    "new": "  unmask_syncthing; remove_guards; unmask_user_manager; systemctl start user@1000.service; chattr +i -- \"$LIVE\" || die",
    "run": "bash bin/repos-move-test.sh signals",
    "tests": [
      "all cases: syncthing never started without the vault"
    ]
  },
  {
    "break": "the script unmounts a path of its own choice",
    "file": "bin/repos-move",
    "old": "umount -- \"$LIVE\" >>",
    "new": "umount -- \"/nonexistent$LIVE\" >>",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 8, check: exit 1, status says restored",
      "step 8, check: the original tree is back",
      "step 8, check: not mounted, no premove, no immutable mountpoint",
      "step 8, check: no guard and no mask left",
      "step 8, check: everything runs again",
      "step 8, check: state",
      "after a restore, seed and cutover work",
      "all cases: no stub was called for a path outside the scratch root"
    ]
  },
  {
    "break": "the state names the copy from step 5 on",
    "file": "bin/repos-move",
    "old": "  begin 5 \"set the original aside\"",
    "new": "  need_state tree=4tb; begin 5 \"set the original aside\"",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "kill after the rename: the state names the original",
      "kill in the final copy: the original tree is back",
      "kill in the final copy: not mounted, no premove, no immutable mountpoint",
      "kill in the final copy: fstab and crypttab as before",
      "kill in the final copy: no guard and no mask left",
      "kill in the final copy: everything runs again",
      "kill in the final copy: state",
      "power loss in the proof: the original tree is back",
      "power loss in the proof: not mounted, no premove, no immutable mountpoint",
      "power loss in the proof: fstab and crypttab as before",
      "power loss in the proof: no guard and no mask left",
      "power loss in the proof: everything runs again",
      "power loss in the proof: state"
    ]
  },
  {
    "break": "a restore leaves a premove behind",
    "file": "bin/repos-move",
    "old": "  attempt \"crypttab\" tab_undo crypttab \"$CRYPTTAB\"",
    "new": "  mkdir \"$PREMOVE\"; attempt \"crypttab\" tab_undo crypttab \"$CRYPTTAB\"",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "resume after an incomplete restore: not mounted, no premove, no immutable mountpoint",
      "resume after an incomplete restore: state",
      "rename back fails, resumed: not mounted, no premove, no immutable mountpoint"
    ]
  },
  {
    "break": "another fstab entry is accepted",
    "file": "bin/repos-move",
    "old": "if (foreign) exit 1;",
    "new": "",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, another fstab entry: refused"
    ]
  },
  {
    "break": "an empty source is accepted",
    "file": "bin/repos-move",
    "old": "  has_entries \"$LIVE\" || die \"source is empty: $LIVE\"\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh preflight seed",
    "tests": [
      "preflight, an empty source: refused",
      "seed, empty source: aborts"
    ]
  },
  {
    "break": "the result does not reach the status file",
    "file": "bin/repos-move",
    "old": "  set_status \"$1$2\"\n",
    "new": "  log \"$1$2\"\n",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: status"
    ]
  },
  {
    "break": "containers are not started",
    "file": "bin/repos-move",
    "old": "  start_containers\n  # mirror is not touched",
    "new": "  # mirror is not touched",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: containers run again, also one without a restart policy"
    ]
  },
  {
    "break": "the mounted tree gets another mode",
    "file": "bin/repos-move",
    "old": "  start_containers\n  # mirror is not touched",
    "new": "  chmod 0755 \"$LIVE\"; start_containers\n  # mirror is not touched",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: mode 0750 on the mounted tree",
      "verify: exit 0 after the cutover"
    ]
  },
  {
    "break": "rollback does not check the free space",
    "file": "bin/repos-move",
    "old": "[ \"$free\" -ge \"$need\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback without room: aborts",
      "rollback without room: nothing written"
    ]
  },
  {
    "break": "the 4TB tree is not put back in service",
    "file": "bin/repos-move",
    "old": "if set_state op=cutover tree=4tb writers=1 && ( do_forward ); then",
    "new": "if set_state op=cutover tree=4tb writers=1; then",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback without room: the 4TB tree is back in service",
      "rollback without room: verify passes",
      "rollback, proof fails: the 4TB tree is back in service"
    ]
  },
  {
    "break": "fstab still mounts the copy while it is copied back",
    "file": "bin/repos-move",
    "old": "  undo_fstab || die \"cannot take the 4TB tree out of $FSTAB\"\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "power loss during a rollback: nothing is mounted at boot, docker is down"
    ]
  },
  {
    "break": "a second rollback reuses the backup directory",
    "file": "bin/repos-move",
    "old": "  while [ -L \"$dir\" ] || { [ -e \"$dir\" ] && ! { real_directory \"$dir\" && is_empty \"$dir\"; }; }; do",
    "new": "  while [ -L \"$dir\" ]; do",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "second rollback: the first original is not overwritten"
    ]
  },
  {
    "break": "seed overwrites the stranded tree",
    "file": "bin/repos-move",
    "old": "copy=no syncthing=held stranded=1",
    "new": "copy=no syncthing=held stranded=0",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: a later seed does not overwrite the newer 4TB tree"
    ]
  },
  {
    "break": "undo rewrites an fstab it never changed",
    "file": "bin/repos-move",
    "old": "{ [ \"$name\" = fstab ] && fstab_awk present; }; then",
    "new": "[ \"$name\" = fstab ]; then",
    "run": "bash bin/repos-move-test.sh proof busy steps signals restore resume",
    "tests": [
      "added repo: fstab and crypttab as before",
      "open file: fstab and crypttab as before",
      "step 5, rename: fstab and crypttab as before",
      "step 5, chattr: fstab and crypttab as before",
      "step 5, lsof: fstab and crypttab as before",
      "step 6, final copy: fstab and crypttab as before",
      "step 7, proof: fstab and crypttab as before",
      "SIGTERM: fstab and crypttab as before",
      "SIGTERM during the rename and again during the restore: fstab and crypttab as before",
      "resume after an incomplete restore: fstab and crypttab as before",
      "rename back fails, resumed: fstab and crypttab as before",
      "kill in step 3: fstab and crypttab as before",
      "kill after the rename: fstab and crypttab as before",
      "power loss after the rename: fstab and crypttab as before",
      "kill during a restore: fstab and crypttab as before"
    ]
  },
  {
    "break": "restore releases syncthing after --no-copy",
    "file": "bin/repos-move",
    "old": "  if syncthing_held; then\n    log \"syncthing stays masked",
    "new": "  if false; then\n    log \"syncthing stays masked",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: services run, but not syncthing",
      "no-copy: syncthing stays masked across a boot",
      "no-copy: a later resume does not release syncthing",
      "no-copy: a cutover does not release syncthing"
    ]
  },
  {
    "break": "preflight does not know the hold",
    "file": "bin/repos-move",
    "old": "  if syncthing_held && syncthing_masked; then\n    die",
    "new": "  if false; then\n    die",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: preflight refuses while syncthing is held"
    ]
  },
  {
    "break": "the status does not say how to release syncthing",
    "file": "bin/repos-move",
    "old": "  if syncthing_held && syncthing_masked; then\n    held=",
    "new": "  if false; then\n    held=",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: the status says why and names the command that releases syncthing"
    ]
  },
  {
    "break": "a cutover keeps an old hold",
    "file": "bin/repos-move",
    "old": "mirror=clean copy=yes syncthing=free",
    "new": "mirror=clean copy=yes",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: after the release and a new copy, a cutover works and syncthing runs"
    ]
  },
  {
    "break": "a login on the 4TB tree is not recorded",
    "file": "bin/repos-move",
    "old": "  if is_mounted \"$LIVE\" && ! set_state writers=1; then",
    "new": "  if false; then",
    "run": "bash bin/repos-move-test.sh restore",
    "tests": [
      "restore fails with the 4TB tree mounted: the state records writers before the login",
      "restore fails with the 4TB tree mounted, then resume fails: the work of the login survives"
    ]
  },
  {
    "break": "only the exact fstab line is taken out",
    "file": "bin/repos-move",
    "old": "bind = (at_live && plain($1) == source)",
    "new": "bind = ($0 == line)",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "fstab line spaced anew, with an option: verify passes",
      "fstab line spaced anew: the rollback takes it out, a boot mounts nothing"
    ]
  },
  {
    "break": "a rollback starts with another fstab entry in the way",
    "file": "bin/repos-move",
    "old": "  ! fstab_awk foreign || die \"$FSTAB has another entry for $LIVE: take it out first\"\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "another fstab entry for the tree: rollback refused before any change"
    ]
  },
  {
    "break": "verify accepts an fstab line without nofail",
    "file": "bin/repos-move",
    "old": "fstab_awk ours",
    "new": "fstab_awk present",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "verify: fails when fstab lost nofail"
    ]
  },
  {
    "break": "the forward recovery forgets a partial original",
    "file": "bin/repos-move",
    "old": "need_state op=complete phase=done\n",
    "new": "need_state op=complete phase=done mirror=clean\n",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "partial rollback: still recorded with the 4TB tree back in service",
      "partial rollback, then no-copy: warns that the original is part old, part new"
    ]
  },
  {
    "break": "a service that does not start undoes the move",
    "file": "bin/repos-move",
    "old": "  if [ -n \"$bad\" ]; then\n    printf",
    "new": "  if [ -n \"$bad\" ]; then\n    die \"$bad\"; printf",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, docker.service does not start: failure, named in the status",
      "step 9, docker.service does not start: the 4TB tree stays, the original is untouched",
      "step 9, cron.service does not start: failure, named in the status",
      "step 9, cron.service does not start: the 4TB tree stays, the original is untouched",
      "step 9, user@1000.service does not start: failure, named in the status",
      "step 9, user@1000.service does not start: the 4TB tree stays, the original is untouched",
      "step 9, borg does not start: failure, the move stays"
    ]
  },
  {
    "break": "resume does not take a degraded move",
    "file": "bin/repos-move",
    "old": "none|restored|complete) log \"nothing to resume",
    "new": "none|restored|complete|degraded) log \"nothing to resume",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, docker.service does not start: resume finishes, verify passes",
      "step 9, cron.service does not start: resume finishes, verify passes",
      "step 9, user@1000.service does not start: resume finishes, verify passes"
    ]
  },
  {
    "break": "rollback does not take a degraded move",
    "file": "bin/repos-move",
    "old": "    complete|degraded) ;;\n",
    "new": "    complete) ;;\n",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, degraded: a rollback is possible"
    ]
  },
  {
    "break": "a vault that vanishes in step 9 is not noticed",
    "file": "bin/repos-move",
    "old": "bad+=\" user@$OWNER_UID.service\"; }\n  [ -d \"$LIVE/$VAULT/.stfolder\" ] ||",
    "new": "bad+=\" user@$OWNER_UID.service\"; }\n  true ||",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, vault: the original directory is back",
      "step 9, vault: no marker, fstab as before",
      "step 9, vault: resume finishes once the vault is back"
    ]
  },
  {
    "break": "restore starts syncthing without its vault",
    "file": "bin/repos-move",
    "old": "  elif [ ! -d \"$LIVE/$VAULT/.stfolder\" ]; then",
    "new": "  elif false; then",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, vault: exit 1, status says restored",
      "step 9, vault: syncthing stays masked without its vault"
    ]
  },
  {
    "break": "resume forgets --no-copy",
    "file": "bin/repos-move",
    "old": "no_copy_chosen() { [ \"${S[op]}\" = rollback ] &&",
    "new": "no_copy_chosen() { false &&",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy, killed, disk dead: resume finishes it, syncthing stays masked",
      "no-copy fails: not turned back to the 4TB tree, login works, syncthing stays masked",
      "no-copy, incomplete restore: syncthing stays masked",
      "no-copy, incomplete restore, then resume: syncthing stays masked"
    ]
  },
  {
    "break": "--no-copy is not recorded",
    "file": "bin/repos-move",
    "old": "need_state op=rollback step=0 phase=begin copy=no",
    "new": "need_state op=rollback step=0 phase=begin copy=yes",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy, killed: the choice is on disk"
    ]
  },
  {
    "break": "a hangup stops --no-copy",
    "file": "bin/repos-move",
    "old": "  trap '' HUP\n  SIGNALS=(TERM INT QUIT)\n",
    "new": "  :\n",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy: a hangup when the sessions end does not stop it"
    ]
  },
  {
    "break": "a failed forward recovery leaves the login masked",
    "file": "bin/repos-move",
    "old": "  ( load_state; allow_login )\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback and recovery fail: login works, docker, cron and syncthing stay down"
    ]
  },
  {
    "break": "rollback records only what runs now",
    "file": "bin/repos-move",
    "old": "record_running keep ||",
    "new": "record_running ||",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy, disk dead at boot: what ran at the cutover runs again"
    ]
  },
  {
    "break": "a mount below the destination is accepted",
    "file": "bin/repos-move",
    "old": "  need_no_mount_below \"$2\"\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh proof",
    "tests": [
      "a mount below the copy: refused before any change, --delete does not reach it"
    ]
  },
  {
    "break": "the space check counts bytes only",
    "file": "bin/repos-move",
    "old": "files * 8192",
    "new": "files * 0",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: small files count as whole blocks"
    ]
  },
  {
    "break": "rollback skips files that differ only in content",
    "file": "bin/repos-move",
    "old": "run rsync -aHAXc --numeric-ids --delete --backup",
    "new": "run rsync -aHAX --numeric-ids --delete --backup",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: a change with the same size and mtime comes along"
    ]
  },
  {
    "break": "a missing state key gets a default",
    "file": "bin/repos-move",
    "old": "[ -n \"${seen[$key]:-}\" ] || die",
    "new": "true || die",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "state file without a key: refused"
    ]
  },
  {
    "break": "verify does not miss the container list",
    "file": "bin/repos-move",
    "old": "  check \"the container list of the cutover exists\" [ -f \"$STATE_DIR/containers\" ]\n",
    "new": "",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "verify: fails when the container list is missing"
    ]
  },
  {
    "break": "the usage text lacks --collect",
    "file": "bin/repos-move",
    "old": "  systemd-run --collect --unit=repos-resume",
    "new": "  systemd-run --unit=repos-resume",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "usage: a systemd-run line with --collect for each mode that needs one, --pty for --no-copy"
    ]
  },
  {
    "break": "the proof reads the page cache",
    "file": "bin/repos-move",
    "old": "  drop_page_cache ||",
    "new": "  true ||",
    "run": "bash bin/repos-move-test.sh cutover",
    "tests": [
      "cutover: the page cache is dropped before the proof"
    ]
  },
  {
    "break": "the temporary name of the marker is not reserved",
    "file": "bin/repos-move",
    "old": "  [ ! -e \"$LIVE/$MARKER_NAME.repos-move.tmp\" ] && [ ! -L \"$LIVE/$MARKER_NAME.repos-move.tmp\" ] ||",
    "new": "  true ||",
    "run": "bash bin/repos-move-test.sh preflight",
    "tests": [
      "preflight, a file at the temporary name of the marker: refused"
    ]
  },
  {
    "break": "files created at the mountpoint stop the restore",
    "file": "bin/repos-move",
    "old": "      set_stray_aside || return 1",
    "new": "      return 1",
    "run": "bash bin/repos-move-test.sh resume",
    "tests": [
      "power loss after the rename: files created at boot are set aside and named",
      "power loss after the rename: the original tree is back",
      "power loss after the rename: not mounted, no premove, no immutable mountpoint",
      "power loss after the rename: no guard and no mask left",
      "power loss after the rename: everything runs again",
      "power loss after the rename: state"
    ]
  },
  {
    "break": "a link at the backup path is used",
    "file": "bin/repos-move",
    "old": "  while [ -L \"$dir\" ] || { [ -e \"$dir\" ] && ! { real_directory \"$dir\" && is_empty \"$dir\"; }; }; do",
    "new": "  while [ -e \"$dir\" ] && ! is_empty \"$dir/.\"; do",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: a link at the backup path is not used"
    ]
  },
  {
    "break": "the marker counts as content",
    "file": "bin/repos-move",
    "old": "-mindepth 1 -maxdepth 1 ! -name \"$MARKER_NAME\" -print",
    "new": "-mindepth 1 -maxdepth 1 -print",
    "run": "bash bin/repos-move-test.sh rollback",
    "tests": [
      "rollback: a 4TB tree that holds only the marker counts as empty"
    ]
  },
  {
    "break": "verify accepts a degraded move",
    "file": "bin/repos-move",
    "old": "[ \"$bad\" = 0 ] || { set_status \"FAILED verify",
    "new": "true || { set_status \"FAILED verify",
    "run": "bash bin/repos-move-test.sh steps",
    "tests": [
      "step 9, docker.service does not start: verify fails",
      "step 9, cron.service does not start: verify fails",
      "step 9, user@1000.service does not start: verify fails"
    ]
  },
  {
    "break": "user services start without the marker",
    "file": "bin/repos-move",
    "old": "AssertPathExists=%s\\n' \"$LIVE/$MARKER_NAME\"",
    "new": "AssertPathExists=%s\\n' /",
    "run": "bash bin/repos-move-test.sh no_copy",
    "tests": [
      "no-copy, disk dead at boot: the guards held the services down"
    ]
  }
]
```
