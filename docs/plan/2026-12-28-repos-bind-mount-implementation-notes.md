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
