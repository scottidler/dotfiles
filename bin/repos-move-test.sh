#!/bin/bash
# repos-move-test.sh: fixture matrix for bin/repos-move.
#
# The script moves a home directory as root, so nothing here may reach the real
# system, whatever a test forgets:
#   - Everything runs in rootless user, mount and pid namespaces. Every mount is
#     read-only but the scratch directory, and /run is an empty tmpfs, so there
#     is no systemd, D-Bus or docker socket. The test stops if a live path is
#     still writable.
#   - repos-move prefixes every path with the scratch root $T outside of real
#     root, and refuses to run unless systemctl, umount, docker and the other
#     system commands are the stubs in $T/bin.
#   - $T is a small tmpfs and the script runs with a file size limit, so a broken
#     copy cannot fill a real disk either.
#
# The 4TB disk is a tmpfs mounted from the name /dev/mapper/4tb, so findmnt
# prints what it prints on ripr. The systemctl stub mounts by the fstab line,
# honours masks and drop-ins, and its user services write into the vault. rsync,
# git, lsof, find and mv are the real ones. A line "<action> <pattern>" in
# $T/sim/ctl makes a command fail, or kills or stops the run when it is called.
set -u
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd)"
RM="$HERE/repos-move"

die() { echo "repos-move-test: $*" >&2; exit 1; }

if [ -z "${RM_TEST_SCRATCH:-}" ]; then
  RM_TEST_SCRATCH="$(realpath "$(mktemp -d "${TMPDIR:-/tmp}/repos-move-test.XXXXXX")")" || exit 1
  export RM_TEST_SCRATCH
  unshare -rmpf --mount-proc --kill-child bash "$0" "$@" &
  namespace=$!
  # unshare holds TERM back, and the whole namespace ends with it.
  trap 'kill -KILL "$namespace" 2>/dev/null' TERM INT HUP
  wait "$namespace"; rc=$?
  wait "$namespace" 2>/dev/null
  rm -rf -- "${RM_TEST_SCRATCH:?}"   # regenerable: this run's own mktemp fixtures
  exit "$rc"
fi

W="${RM_TEST_SCRATCH:?}"
[ "$(awk '{ print $3 }' /proc/self/uid_map)" != 4294967295 ] || die "not in a user namespace"
mount --bind "$W" "$W" && mount -t tmpfs tmpfs /run || die "cannot build the namespace"
while IFS= read -r target; do
  [ "$target" = "$W" ] || mount -o remount,bind,ro "$target" 2>/dev/null
done < <(findmnt -nlo TARGET)
for live in / /etc /root /var /home /home/saidler /home/saidler/repos /media/saidler/4tb /tmp /usr "$HERE"; do
  [ ! -w "$live" ] || die "live path is writable: $live"
done
[ -w "$W" ] || die "the scratch directory is not writable"
mkdir "$W/tmp" "$W/t"
export TMPDIR="$W/tmp"
cd "$W" || exit 1

pass=0
fail=0
eq() { # eq <label> <expected> <actual>
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
    printf 'PASS  %s\n' "$1"
  else
    fail=$((fail + 1))
    printf 'FAIL  %s\n      want [%s]\n      got  [%s]\n' "$1" "$2" "$3"
  fi
}
yes_if() { if "$@" > /dev/null 2>&1; then echo yes; else echo no; fi; }

T="$W/t"
LIVE="$T/home/saidler/repos"
PREMOVE="$LIVE.premove"
DISPLACED="$LIVE.premove-displaced"
DISK="$T/media/saidler/4tb"
DEST="$DISK/repos"
STATE_DIR="$T/root/repos-move"
VAULT="$LIVE/scottidler/obsidian"
LOG="$T/var/log/repos-move.log"
MARKER=.repos-on-4tb

# --- stubs ---------------------------------------------------------------------------

mkdir "$W/stubs"
cat > "$W/stubs/stub" <<'EOF'
#!/bin/bash
name="$(basename "$0")"
T="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$T/.repos-move-test-root" ] || exit 97
LIVE="$T/home/saidler/repos"
sim="$T/sim"
printf '%s %s\n' "$name" "$*" >> "$sim/calls"
# Every process of the run at once: timeout(1) gave this one its own group.
power_loss() { kill -9 -- "-$(cat "$T/root/repos-move/pid")"; kill -9 0; }
after=""
while read -r action pattern; do
  # shellcheck disable=SC2053 # a glob on purpose
  [[ "$name $*" == $pattern ]] || continue
  case "$action" in
    fail) echo "$name: failed by the test" >&2; exit 1 ;;
    fail-once) sed -i '/^fail-once /d' "$sim/ctl"; echo "$name: failed by the test" >&2; exit 1 ;;
    kill) power_loss ;;
    kill-after) after=kill ;;
    term) kill -TERM "$(cat "$T/root/repos-move/pid")"; sleep 0.3 ;;
    hup) kill -HUP "$(cat "$T/root/repos-move/pid")"; sleep 0.3 ;;
    vault-gone) rmdir "$LIVE/scottidler/obsidian/.stfolder" 2>/dev/null ;;
    warn) echo "lsof: WARNING: can't opendir($LIVE.premove/x): Input/output error" >&2 ;;
  esac
done < <(cat "$sim/ctl")
finish() { [ -z "$after" ] || power_loss; exit "$1"; }

# Only these change something, and only below $T.
inside() { case "$(realpath -m -- "$1")" in "$T"/*) ;; *) echo "$name: $1" >> "$T/../outside"; exit 99 ;; esac; }
immutable() { grep -qxF -- "$1" "$sim/immutable"; }
masked() { [ "$(readlink "$T/etc/systemd/$1/$2")" = /dev/null ] || [ "$(readlink "$T/run/systemd/$1/$2")" = /dev/null ]; }
start_user_unit() {
  local dropin="$T/etc/systemd/user/$1.d/50-repos-mounted.conf" path
  ! masked user "$1" || return 1
  if [ -e "$dropin" ]; then
    path="$(sed -n 's/^AssertPathExists=//p' "$dropin")"
    [ -e "$path" ] || return 1
  fi
  if [ "$1" = syncthing.service ] && [ ! -d "$LIVE/scottidler/obsidian/.stfolder" ]; then
    echo "syncthing started without the vault" >> "$T/../disaster"
  fi
  [ -e "$sim/user/$1" ] && return 0
  touch "$sim/user/$1"
  if [ "$1" = borg.service ] && [ -e "$sim/borg-writes" ]; then
    echo "work" >> "$LIVE/scottidler/obsidian/written-by-borg" && echo "edited" > "$LIVE/scottidler/obsidian/note.md"
  fi
  return 0
}
start_unit() {
  local from to
  ! masked system "$1" || { echo "$1 is masked" >&2; return 1; }
  case "$1" in
    home-saidler-repos.mount)
      read -r from to < <(awk -v live="$LIVE" '$2 == live { print $1, $2 }' "$T/etc/fstab")
      [ -n "$from" ] && inside "$from" && inside "$to" && findmnt --mountpoint "$T/media/saidler/4tb" > /dev/null &&
        /usr/bin/mount --bind "$from" "$to" ;;
    repos-mounted.service)
      "$(sed -n 's/^ExecStart=//p' "$T/etc/systemd/system/$1")" && touch "$sim/system/$1" ;;
    docker.service)
      if grep -qsx 'Requires=repos-mounted.service' "$T/etc/systemd/system/docker.service.d/50-repos-mounted.conf"; then
        [ -e "$sim/system/repos-mounted.service" ] || start_unit repos-mounted.service || return 1
      fi
      touch "$sim/system/$1"
      while read -r c; do touch "$sim/containers/$c"; done < "$sim/restart-always" ;;
    user@1000.service)
      [ -e "$sim/system/$1" ] && return 0
      touch "$sim/system/$1"
      for u in borg.service cortex.service syncthing.service; do start_user_unit "$u"; done
      return 0 ;;
    *) touch "$sim/system/$1" ;;
  esac
}

case "$name" in
  systemctl)
    scope=system where=etc/systemd/system
    args=()
    for a in "$@"; do
      case "$a" in
        --user) scope=user ;;
        --global) where=etc/systemd/user ;;
        --runtime) where=run/systemd/system ;;
        -p|--value) ;;
        *) args+=("$a") ;;
      esac
    done
    set -- "${args[@]}"
    unit="${2:-}"
    [ "$scope" = system ] || [ -e "$sim/system/user@1000.service" ] || { echo "no user bus" >&2; exit 1; }
    case "$1" in
      is-active) if [ -e "$sim/$scope/$unit" ]; then echo active; else echo inactive; exit 3; fi ;;
      start) if [ "$scope" = user ]; then start_user_unit "$unit"; else start_unit "$unit"; fi; finish $? ;;
      stop)
        rm -f -- "${sim:?}/system/${unit:?}"
        case "$unit" in
          docker.service) rm -f -- "${sim:?}"/containers/* ;;
          user@1000.service) rm -f -- "${sim:?}"/user/* ;;
        esac
        finish 0 ;;
      show) if masked system "$3"; then echo masked; else echo loaded; fi ;;
      mask) mkdir -p "$T/$where"; ln -sfn /dev/null "$T/$where/$unit"; finish $? ;;
      unmask) [ ! -L "$T/$where/$unit" ] || unlink "${T:?}/${where:?}/${unit:?}"; finish 0 ;;
      daemon-reload) finish 0 ;;
      *) echo "systemctl stub: $*" >&2; exit 98 ;;
    esac ;;
  umount) for p; do :; done; inside "$p"; /usr/bin/umount "$@"; finish $? ;;
  chattr) for p; do :; done; inside "$p"
    case "$1" in
      +i) echo "$p" >> "$sim/immutable" ;;
      -i) grep -vxF -- "$p" "$sim/immutable" > "$sim/immutable.new"; cat "$sim/immutable.new" > "$sim/immutable" ;;
    esac
    finish 0 ;;
  lsattr) for p; do :; done; if immutable "$p"; then echo "----i---------e------- $p"; else echo "--------------e------- $p"; fi ;;
  mv|rmdir)
    for p in "$@"; do ! immutable "$p" || { echo "$name: $p: Operation not permitted" >&2; exit 1; }; done
    "/usr/bin/$name" "$@"; finish $? ;;
  docker)
    case "$1" in
      ps) ls "$sim/containers" ;;
      inspect) for c; do :; done
        [ -e "$sim/known/$c" ] || exit 1
        if [ -e "$sim/containers/$c" ]; then r=true; else r=false; fi
        case "$3" in *RestartPolicy*) echo "$r $(cat "$sim/known/$c")" ;; *) echo "$r" ;; esac ;;
      start) touch "$sim/containers/$2" ;;
    esac ;;
  lsblk) printf '/dev/dm-0 crypt\n/dev/nvme0n1 disk\n' ;;
  smartctl) if [ -e "$sim/disk-failing" ]; then echo "SMART overall-health self-assessment test result: FAILED!"; exit 8
    else echo "SMART overall-health self-assessment test result: PASSED"; fi ;;
  setpriv) while [ "$1" != -- ]; do shift; done; shift; exec "$@" ;;
  lsof|rsync) "/usr/bin/$name" "$@"; finish $? ;;
esac
EOF
chmod +x "$W/stubs/stub"

# --- fixture ---------------------------------------------------------------------------

# Everything git does here ignores the config of whoever runs the test.
export GIT_CONFIG_GLOBAL="$W/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
cat > "$W/gitconfig" <<'EOF'
[user]
  name = t
  email = t@t
[init]
  defaultBranch = main
[protocol "file"]
  allow = always
EOF

new_repo() { git init -q "$1" && echo one > "$1/file" && git -C "$1" add file && git -C "$1" commit -qm one; }

build_tree() {
  mkdir -p "$LIVE/org" "$LIVE/scottidler" "$DISK/cargo-target/x"
  new_repo "$VAULT"
  mkdir "$VAULT/.stfolder"
  echo original > "$VAULT/note.md"
  new_repo "$LIVE/org/upstream"
  # clone: 1 unpushed commit, 1 stash, dirty files, a linked worktree in .wt,
  # and settings that run a program when git looks at the tree.
  git clone -q "$LIVE/org/upstream" "$LIVE/org/clone"
  ( cd "$LIVE/org/clone" && echo two > two && git add two && git commit -qm two &&
    echo stashed >> file && git stash -q && git worktree add -q .wt/topic -b topic && echo d1 > d1 && echo d2 > d2 &&
    printf '#!/bin/sh\necho ran >> %s\n' "$T/sim/canary" > "$T/sim/program" && chmod +x "$T/sim/program" &&
    git config core.fsmonitor "$T/sim/program" && git config filter.x.clean "$T/sim/program" &&
    echo 'file filter=x' > .git/info/attributes && touch -d '2020-01-01' file )
  git clone -q --shared "$LIVE/org/upstream" "$LIVE/org/shared"
  git -C "$LIVE/org/shared" commit -q --allow-empty -m own
  git clone -q --bare "$LIVE/org/upstream" "$LIVE/org/bare/.bare"
  echo 'gitdir: ./.bare' > "$LIVE/org/bare/.git"
  git -C "$LIVE/org/bare" worktree add -q "$LIVE/org/bare/main" main
  new_repo "$LIVE/org/super"
  git -C "$LIVE/org/super" submodule --quiet add "$LIVE/org/upstream" sub 2>/dev/null
  git -C "$LIVE/org/super" commit -qm sub
  # A fixture that git fsck rejects, like the ones in gitea and gollum.
  git init -q --bare "$LIVE/org/fixture.git"
  : > "$LIVE/org/fixture.git/refs/heads/.keep"
  # Two bad refs, made in the opposite order to the copy: git fsck names them in
  # directory order, so the same repo gives its messages in another order there.
  : > "$LIVE/org/fixture.git/refs/heads/.gitkeep"
  # An empty .git file, like the one uv leaves in its cache.
  mkdir "$LIVE/org/uv" && : > "$LIVE/org/uv/.git"
  mkdir "$LIVE/odd"
  printf 'x' > "$LIVE/odd/"$'new\nline'
  printf 'x' > "$LIVE/odd/"$'latin-\xe9'
  ln -s $'to\nnowhere \xff' "$LIVE/odd/"$'link\n\xfe'
  ln "$LIVE/odd/"$'new\nline' "$LIVE/odd/hardlink"
  ln -s "$DISK/cargo-target/x" "$LIVE/org/clone/target"
  chmod 0775 "$LIVE"
}
STORES=8   # vault upstream clone shared bare super super/sub fixture

detach() { umount -l "$1" 2>/dev/null; }

fresh() { # fresh [tmpfs options]
  local name
  detach "$LIVE"; detach "$DISK"; detach "$T"
  mount -t tmpfs -o size=2G tmpfs "$T" || die "cannot mount the scratch root"
  mkdir -p "$T"/{bin,sim/{system,user,containers,known},etc/systemd/{system,user},root,var/log,run} \
    "$T/home/saidler/.local/bin" "$DISK" "$T/proc/self" "$T/proc/sys/kernel/random" "$T/proc/sys/vm" "$T/sys/fs/cgroup"
  : > "$T/.repos-move-test-root"
  for name in systemctl umount chattr lsattr docker smartctl lsblk setpriv lsof rsync mv rmdir; do
    ln -s "$W/stubs/stub" "$T/bin/$name"
  done
  : > "$T/sim/calls"; : > "$T/sim/ctl"; : > "$T/sim/immutable"; : > "$T/sim/borg-writes"
  echo '0::/system.slice/repos-cutover.service' > "$T/proc/self/cgroup"
  echo 11111111-aaaa > "$T/proc/sys/kernel/random/boot_id"
  mount -t tmpfs -o "${1:-size=100G}" /dev/mapper/4tb "$DISK" || die "cannot mount the scratch disk"
  # No newline at the end of fstab: the new line must not join the last one.
  printf '# comment\n/dev/root / ext4 defaults 0 1\n/dev/mapper/4tb %s ext4 defaults,noatime,nofail 0 2' "$DISK" > "$T/etc/fstab"
  printf 'dm_crypt-0 UUID=a none luks\n4tb UUID=b /etc/key luks,discard\n' > "$T/etc/crypttab"
  cp "$T/etc/fstab" "$W/fstab.before"; cp "$T/etc/crypttab" "$W/crypttab.before"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> %s\n' "$T/sim/alerts" > "$T/sim/ntfy-send"
  chmod +x "$T/sim/ntfy-send"
  ln -s "$T/sim/ntfy-send" "$T/home/saidler/.local/bin/ntfy-send"
  touch "$T"/sim/system/{cron.service,anacron.timer,docker.socket,docker.service,user@1000.service} \
    "$T"/sim/user/{borg.service,cortex.service,syncthing.service} "$T"/sim/containers/{caddy,once}
  echo always > "$T/sim/known/caddy"; echo no > "$T/sim/known/once"
  echo caddy > "$T/sim/restart-always"
  if [ -d "$W/template" ]; then
    cp -a "$W/template" "$LIVE"; cp -a "$W/program" "$T/sim/program"; mkdir -p "$DISK/cargo-target/x"
  else
    build_tree || die "cannot build the fixture"
    cp -a "$LIVE" "$W/template"; cp -a "$T/sim/program" "$W/program"
  fi
  [ ! -e "$T/sim/canary" ] || unlink "$T/sim/canary"
}

ctl() { printf '%s\n' "$@" > "$T/sim/ctl"; }
# rm_ <mode>: repos-move in its own process group, as a systemd unit would be.
rm_() {
  ( ulimit -f 65536   # KiB
    exec setsid -w env REPOS_MOVE_TEST_ROOT="$T" REPOS_MOVE_TEST_WAIT=3 "$RM" "$@" > "$T/sim/out" 2>&1 )
}
snap() { tar --sort=name --numeric-owner -C "$1" -cf - . | sha256sum; }   # names, content, modes, owners, mtimes, links
state() { sed -n "s/^$1=//p" "$STATE_DIR/state"; }
calls() { grep -c -- "$1" "$T/sim/calls"; }
position() { grep -n -m1 -- "$1" "$T/sim/calls" | cut -d: -f1; }
mounted() { findmnt -nro SOURCE --mountpoint "$LIVE"; }
active() { find "$T/sim/system" "$T/sim/user" -type f -printf '%f\n' | sort | tr '\n' ' '; }
ALL_ACTIVE="anacron.timer borg.service cortex.service cron.service docker.service docker.socket syncthing.service user@1000.service "
guards() { find "$T/etc/systemd" "$T/usr" "$T/run" ! -type d 2>/dev/null | wc -l; }
status_has() { yes_if grep -q -- "$1" "$STATE_DIR/status"; }

ready() { # ready: preflight and seed done, SNAP is the tree at that point
  fresh
  rm_ preflight || die "preflight failed: $(cat "$T/sim/out")"
  rm_ seed || die "seed failed: $(cat "$T/sim/out")"
  SNAP="$(snap "$LIVE")"
  : > "$T/sim/calls"
}
moved() { # moved: after a good cutover
  ready
  rm_ cutover || die "cutover failed: $(cat "$T/sim/out")"
  : > "$T/sim/calls"
}

# restored <label>: everything is as it was before the cutover.
restored() {
  # borg writes again once it restarts, so take its two files back first.
  if [ -e "$VAULT/written-by-borg" ]; then
    unlink "$VAULT/written-by-borg"
    cp -p "$W/template/scottidler/obsidian/note.md" "$VAULT/note.md"
    touch -r "$W/template/scottidler/obsidian" "$VAULT"
  fi
  eq "$1: the original tree is back" "$SNAP" "$(snap "$LIVE")"
  eq "$1: not mounted, no premove, no immutable mountpoint" ' no ' "$(mounted) $(yes_if test -e "$PREMOVE") $(cat "$T/sim/immutable")"
  eq "$1: fstab and crypttab as before" yes "$(yes_if eval "cmp $T/etc/fstab $W/fstab.before && cmp $T/etc/crypttab $W/crypttab.before")"
  eq "$1: no guard and no mask left" 0 "$(guards)"
  eq "$1: everything runs again" "$ALL_ACTIVE" "$(active)"
  eq "$1: state" 'restored premove' "$(state op) $(state tree)"
}

reboot() { # reboot: new boot id, no runtime files, fstab mounts, enabled units start
  detach "$LIVE"
  rm -rf -- "${T:?}/run/systemd"   # regenerable: fixture
  rm -f -- "${T:?}"/sim/system/* "${T:?}"/sim/user/* "${T:?}"/sim/containers/*
  : > "$T/sim/ctl"
  echo "22222222-$RANDOM" > "$T/proc/sys/kernel/random/boot_id"
  ( export PATH="$T/bin:$PATH"
    systemctl start home-saidler-repos.mount
    for u in user@1000.service docker.socket docker.service cron.service anacron.timer; do systemctl start "$u"; done ) > /dev/null 2>&1
}

# --- cases -------------------------------------------------------------------------------
# Each group starts from fresh fixtures. Arguments pick groups, default all.

test_safety() {
echo "=== the script cannot reach the real system by accident ==="
fresh
env -u REPOS_MOVE_TEST_ROOT "$RM" preflight > /dev/null 2>&1
eq 'guard: no test root and not root: refused' 2 "$?"
mkdir "$W/unmarked"
eq 'guard: a directory without the mark: refused' "repos-move: not a marked test root: $W/unmarked" \
  "$(REPOS_MOVE_TEST_ROOT="$W/unmarked" "$RM" preflight 2>&1)"
eq 'guard: / as the test root: refused' 'repos-move: not a marked test root: /' "$(REPOS_MOVE_TEST_ROOT=/ "$RM" preflight 2>&1)"
unlink "$T/bin/umount"; rm_ preflight
eq 'guard: a system command without a stub: refused' '2 yes' "$? $(yes_if grep -q 'without a stub for umount' "$T/sim/out")"
ln -s "$W/stubs/stub" "$T/bin/umount"
mv "${T:?}/var" "$W/var-aside"; ln -s /var "$T/var"; rm_ preflight
eq 'guard: a path that leaves the test root: refused' '2 yes' "$? $(yes_if grep -q 'leaves the test root' "$T/sim/out")"
# Real root cannot be had here, so only its entry function runs, told that it is.
sed '$d' "$RM" > "$W/functions"
eq 'guard: the last line is the call of main' 'main "$@"' "$(tail -n 1 "$RM")"
as_real_root() { env "$@" bash -c '. "$0"; is_real_root() { :; }; enter_world; set_paths; echo "$LIVE $PATH $(printenv GIT_DIR || echo none)"; echo "$FSTAB_LINE"' "$W/functions" 2>&1; }
eq 'guard: real root refuses a test variable' 'repos-move: REPOS_MOVE_TEST_ROOT is set: test settings are refused for root' \
  "$(as_real_root REPOS_MOVE_TEST_ROOT="$T")"
eq 'guard: real root takes the real paths, a fixed PATH and no other variable' \
  '/home/saidler/repos /usr/sbin:/usr/bin:/sbin:/bin none' "$(as_real_root GIT_DIR=/x T=/x | head -n 1)"
eq 'guard: the fstab line is the documented one' \
  '/media/saidler/4tb/repos /home/saidler/repos none bind,nofail,x-systemd.requires-mounts-for=/media/saidler/4tb 0 0' \
  "$(as_real_root T=/x | tail -n 1)"
fresh
echo '0::/user.slice/user-1000.slice/session-4.scope' > "$T/proc/self/cgroup"; rm_ cutover
eq 'guard: cutover from a user session: refused' '2 yes' "$? $(yes_if grep -q 'would end its own session' "$T/sim/out")"
}

test_preflight() {
echo "=== preflight ==="
fresh
before="$(snap "$LIVE")"
rm_ preflight; rc=$?
eq 'preflight: exit 0' 0 "$rc"
eq 'preflight: mode 0750' 750 "$(stat -c %a "$LIVE")"
chmod 0775 "$LIVE"
eq 'preflight: changes nothing else in the tree' "$before" "$(snap "$LIVE")"
eq 'preflight: runs no program from a repo config' no "$(yes_if test -e "$T/sim/canary")"
eq 'preflight: counts each object store once' "$STORES" "$(cat "$STATE_DIR/stores.count")"
inv="$STATE_DIR/inventory.txt"
eq 'preflight: inventory of a dirty clone' 1 "$(grep -c "^worktree dirty=[1-9] unpushed=1 $LIVE/org/clone\$" "$inv")"
eq 'preflight: inventory of its linked worktree' 1 "$(grep -c "^worktree dirty=[0-9] unpushed=1 $LIVE/org/clone/.wt/topic\$" "$inv")"
eq 'preflight: inventory of a stash' 1 "$(grep -c "stashed=1 $LIVE/org/clone/.git\$" "$inv")"
eq 'preflight: a bare container is no working tree' 1 "$(grep -c "^bare $LIVE/org/bare\$" "$inv")"
eq 'preflight: an empty .git file is no repo' 1 "$(grep -c "^not-a-repo $LIVE/org/uv/.git\$" "$inv")"
eq 'preflight: names the store that already fails git fsck' org/fixture.git "$(tr '\0' '\n' < "$STATE_DIR/fsck.known")"

preflight_refuses() { # preflight_refuses <label> <message>
  rm_ preflight; local rc=$?
  eq "preflight, $1: refused" '1 yes no' "$rc $(status_has "$2") $(yes_if test -e "$STATE_DIR/preflight.ok")"
}
fresh; echo 'gitdir: /nowhere' > "$LIVE/org/uv/.git"; preflight_refuses 'git refuses a repo' 'git refuses a repo'
fresh; touch "$T/sim/disk-failing"; preflight_refuses 'SMART failure' 'no SMART pass'
fresh size=1G; preflight_refuses 'no room for tree plus 40G' 'not enough space'
fresh; umount "$DISK"; preflight_refuses 'disk not mounted' 'is not a mount from'
fresh; touch "$LIVE/$MARKER"; preflight_refuses 'a marker in the source' 'holds the marker'
fresh; echo mine > "$LIVE/$MARKER.repos-move.tmp"; preflight_refuses 'a file at the temporary name of the marker' 'in the way of the marker'
fresh; mkdir "$PREMOVE"; preflight_refuses 'an old premove' 'already exists'
fresh; printf '\n/x %s none bind 0 0\n' "$LIVE" >> "$T/etc/fstab"; preflight_refuses 'another fstab entry' 'another entry'
fresh; mv "$LIVE" "$W/away1"; mkdir "$LIVE"; preflight_refuses 'an empty source' 'source is empty'
}

test_seed() {
echo "=== seed ==="
fresh; rm_ seed
eq 'seed: needs a preflight' '1 no' "$? $(yes_if test -e "$DEST")"
fresh; rm_ preflight; umount "$DISK"; rm_ seed
eq 'seed, unmounted destination: aborts, writes nothing' '1 yes 0' "$? $(status_has 'is not a mount from') $(find "$DISK" -mindepth 1 | wc -l)"
fresh; rm_ preflight; mkdir "$DEST"; echo precious > "$DEST/precious"; rm_ seed
eq 'seed, unmarked destination: aborts, writes nothing' '1 precious' "$? $(ls -A "$DEST")"
fresh; rm_ preflight; rm_ seed; mv "$DEST" "$DISK/elsewhere"; mkdir "$DEST"; echo precious > "$DEST/precious"; rm_ seed
eq 'seed, another directory at the marked path: aborts' '1 precious' "$? $(ls -A "$DEST")"
fresh; rm_ preflight; mv "$LIVE" "$W/away2"; mkdir -m 0750 "$LIVE"; rm_ seed
eq 'seed, empty source: aborts' '1 yes no' "$? $(status_has 'source is empty') $(yes_if test -e "$DEST")"
fresh; rm_ preflight; rm_ seed; echo stale > "$DEST/stale"; rm_ seed
eq 'seed: does not delete' '0 yes' "$? $(yes_if test -e "$DEST/stale")"
}

test_cutover() {
echo "=== cutover ==="
ready
unlink "$T/sim/borg-writes"
echo stale > "$DEST/stale"
rm_ cutover; rc=$?
eq 'cutover: exit 0' 0 "$rc"
eq 'cutover: status' yes "$(status_has '^OK cutover')"
eq 'cutover: mounted from the 4TB disk' '/dev/mapper/4tb[/repos]' "$(mounted)"
eq 'cutover: the original is untouched at premove' "$SNAP" "$(snap "$PREMOVE")"
eq 'cutover: mode 0750 on the mounted tree' 750 "$(stat -c %a "$LIVE")"
eq 'cutover: a file that is not in the source is gone from the copy' no "$(yes_if test -e "$DEST/stale")"
eq 'cutover: marker on the 4TB tree only' 'yes no' "$(yes_if test -f "$LIVE/$MARKER") $(yes_if test -e "$PREMOVE/$MARKER")"
eq 'cutover: the page cache is dropped before the proof' 1 "$(cat "$T/proc/sys/vm/drop_caches")"
eq 'cutover: the empty mountpoint is immutable' "$LIVE" "$(cat "$T/sim/immutable")"
eq 'cutover: fstab gains exactly one line' "> $DEST $LIVE none bind,nofail,x-systemd.requires-mounts-for=$DISK 0 0" \
  "$(diff <(cat "$W/fstab.before"; echo) "$T/etc/fstab" | grep '^[<>]')"
eq 'cutover: crypttab gains nofail on the 4tb line only' '> 4tb UUID=b /etc/key luks,discard,nofail' \
  "$(diff "$W/crypttab.before" "$T/etc/crypttab" | grep '^>')"
eq 'cutover: everything runs again' "${ALL_ACTIVE/docker.socket /docker.socket repos-mounted.service }" "$(active)"
eq 'cutover: containers run again, also one without a restart policy' 'caddy once ' "$(ls "$T/sim/containers" | tr '\n' ' ')"
eq 'cutover: no mask left, every guard is a real file' '11 0' "$(find "$T/etc/systemd" "$T/usr" -type f | wc -l) $(find "$T/etc/systemd" "$T/usr" "$T/run" -type l | wc -l)"
dropin() { tr '\n' ' ' < "$T/etc/systemd/$1.service.d/50-repos-mounted.conf"; }
eq 'cutover: docker requires the mount' '[Unit] Requires=repos-mounted.service After=repos-mounted.service ' "$(dropin system/docker)"
for u in user@1000 cron; do
  eq "cutover: $u only wants the mount" '[Unit] Wants=repos-mounted.service After=repos-mounted.service ' "$(dropin "system/$u")"
done
for u in borg cortex syncthing; do
  eq "cutover: $u asserts the marker" "[Unit] AssertPathExists=$LIVE/$MARKER " "$(dropin "user/$u")"
done
in_order() { # in_order <pattern>...: the first call of each comes after that of the one before
  local last=0 at p
  for p in "$@"; do at="$(position "$p")"; [ "${at:-0}" -gt "$last" ] || { echo "$p"; return; }; last="$at"; done
  echo yes
}
eq 'cutover: the steps run in the documented order' yes "$(in_order 'systemctl stop cron' 'systemctl stop docker.service' \
  'systemctl --global mask' 'systemctl --runtime mask' 'systemctl stop user@' 'systemctl stop user-1000.slice' 'lsof' 'mv --no-copy' \
  'chattr +i' 'rsync.*--delete --' 'rsync.*nc -i' 'systemctl daemon-reload' 'systemctl start home-saidler' \
  'systemctl start repos-mounted' 'systemctl start user@' 'systemctl --global unmask' 'systemctl start docker.service' 'systemctl start cron')"
rm_ cutover
eq 'cutover: a second one is refused' '1 /dev/mapper/4tb[/repos]' "$? $(mounted)"
rm_ resume
eq 'cutover: nothing to resume' '0 yes' "$? $(yes_if grep -q 'nothing to resume' "$T/sim/out")"

echo "=== verify ==="
rm_ verify; rc=$?
eq 'verify: exit 0 after the cutover' 0 "$rc"
verify_fails() { rm_ verify; eq "verify: fails when $1" "1 yes" "$? $(yes_if grep -q -- "FAIL.*$2" "$T/sim/out")"; }
chmod 0755 "$LIVE"; verify_fails 'the mode is not 0750' 'mode 0750'; chmod 0750 "$LIVE"
mv "$LIVE/$MARKER" "$W/m"; verify_fails 'the marker is gone' "$MARKER"; mv "$W/m" "$LIVE/$MARKER"
unlink "$T/sim/containers/caddy"; verify_fails 'a container is down' 'container caddy'; touch "$T/sim/containers/caddy"
unlink "$T/sim/user/borg.service"; verify_fails 'borg is down' borg; touch "$T/sim/user/borg.service"
unlink "$T/sim/containers/once"; rm_ verify
eq 'verify: a stopped container without a restart policy is a note' 0 "$?"
mv "$STATE_DIR/containers" "$W/m"; verify_fails 'the container list is missing' 'container list'; mv "$W/m" "$STATE_DIR/containers"
sed -i "s|^$DEST $LIVE none bind,nofail,|$DEST  $LIVE none bind,|" "$T/etc/fstab"; verify_fails 'fstab lost nofail' 'with nofail'
umount "$LIVE"; verify_fails 'the tree is not mounted' 'is mounted from'

echo "=== the state file and the usage text ==="
sed -i /^tree=/d "$STATE_DIR/state"; rm_ resume
eq 'state file without a key: refused' '1 yes' "$? $(yes_if grep -q 'lacks the key tree' "$T/sim/out")"
eq 'usage: a systemd-run line with --collect for each mode that needs one, --pty for --no-copy' '4 1' \
  "$("$RM" --help | grep -c 'systemd-run --collect .*repos-move/repos-move') $("$RM" --help | grep -c 'systemd-run --collect --pty .*rollback --no-copy$')"

echo "=== the installed check and alert ==="
check="$T/usr/local/lib/repos-move/repos-mounted-check"
"$check" 2>/dev/null
eq 'check: fails when not mounted' 1 "$?"
mount --bind "$DEST" "$LIVE"; "$check"
eq 'check: passes on the 4TB tree' 0 "$?"
mv "$DEST/$MARKER" "$W/m"; "$check" 2>/dev/null
eq 'check: fails without the marker' 1 "$?"; mv "$W/m" "$DEST/$MARKER"
umount "$LIVE"; mkdir "$DISK/other"; touch "$DISK/other/$MARKER"; mount --bind "$DISK/other" "$LIVE"; "$check" 2>/dev/null
eq 'check: fails on another directory, marker or not' 1 "$?"; umount "$LIVE"
unlink "$T/home/saidler/.local/bin/ntfy-send"
"$T/usr/local/lib/repos-move/repos-mounted-alert"
eq 'alert: sent with nothing mounted and no sender in the home directory' '0 1' "$? $(grep -c 'is not the 4TB mount' "$T/sim/alerts")"
}

test_proof() {
echo "=== the proof ==="
ready
touch -r "$LIVE/org/upstream/file" "$W/when"; echo ONE > "$DEST/org/upstream/file"; touch -r "$W/when" "$DEST/org/upstream/file"
rm_ cutover; rc=$?
eq 'planted content, same size and mtime: exit 1 in the proof' '1 yes' "$rc $(status_has 'the copy is not proven')"
eq 'planted content, same size and mtime: the log names the file' 1 "$(grep -c '^>fc.*org/upstream/file$' "$LOG")"
restored 'planted content'
ready
object="$(cd "$LIVE" && find org/upstream/.git/objects -type f | sort | head -n 1)"
for side in "$LIVE" "$DEST"; do
  touch -r "$side/$object" "$W/when"; chmod u+w "$side/$object"; printf XXXX | dd of="$side/$object" bs=1 conv=notrunc 2>/dev/null
  chmod u-w "$side/$object"; touch -r "$W/when" "$side/$object"
done
SNAP="$(snap "$LIVE")"; rm_ cutover; rc=$?
eq 'a store that broke after preflight, same in both trees: exit 1' '1 yes' "$rc $(yes_if grep -q 'ERROR git fsck failed.*org/upstream' "$LOG")"
restored 'broken store'
ready; new_repo "$LIVE/org/late"; SNAP="$(snap "$LIVE")"; rm_ cutover; rc=$?
eq 'a repo added after preflight: exit 1 before the rename' '1 yes 0' "$rc $(status_has 'number of repos changed') $(calls 'mv --no-copy')"
restored 'added repo'
ready; mkdir "$DEST/below"; mount -t tmpfs tmpfs "$DEST/below"; echo precious > "$DEST/below/precious"; rm_ cutover; rc=$?
eq 'a mount below the copy: refused before any change, --delete does not reach it' '1 yes precious' \
  "$rc $(status_has 'something is mounted below') $(cat "$DEST/below/precious")"
umount "$DEST/below"
}

test_busy() {
echo "=== a tree in use ==="
ready
exec 7< "$LIVE/org/upstream/file"; rm_ cutover; rc=$?
exec 7<&-
eq 'open file: exit 1 before the rename' '1 yes 0' "$rc $(status_has 'is in use') $(calls 'mv --no-copy')"
restored 'open file'
ready; ctl 'fail lsof *'; rm_ cutover; rc=$?
eq 'lsof that errors: exit 1 before the rename' '1 0' "$rc $(calls 'mv --no-copy')"
restored 'lsof that errors'
ready; ctl 'warn lsof *premove'; rm_ cutover; rc=$?
eq 'lsof that cannot read the tree but exits 0: exit 1' '1 yes' "$rc $(yes_if grep -q 'lsof failed' "$LOG")"
restored 'lsof that cannot read'
ready; mkdir -p "$T/sys/fs/cgroup/system.slice/cron.service"; echo 'populated 1' > "$T/sys/fs/cgroup/system.slice/cron.service/cgroup.events"
rm_ cutover; rc=$?
eq 'a cron child that survives: exit 1 before the rename' '1 yes 0' "$rc $(status_has 'child of cron.service') $(calls 'mv --no-copy')"
restored 'cron child'
}

test_steps() {
echo "=== a failure in each step from 5 to 9 restores the original ==="
fails_at() { # fails_at <label> <ctl line> <step> [<status>]
  ready; ctl "$2"; rm_ cutover; local rc=$?
  eq "$1: exit 1, status says restored" '1 yes' "$rc $(status_has "${4:-RESTORED: the original tree is back}")"
  eq "$1: it was step $3" "$3" "$(sed -n 's/.* step \([0-9]\): .*/\1/p' "$LOG" | sort -n | tail -n 1)"
}
fails_at 'step 5, rename' 'fail-once mv --no-copy*' 5; restored 'step 5, rename'
fails_at 'step 5, chattr' 'fail chattr +i*' 5; restored 'step 5, chattr'
fails_at 'step 5, lsof' 'fail lsof *premove' 5; restored 'step 5, lsof'
fails_at 'step 6, final copy' 'fail rsync *--delete -- *' 6; restored 'step 6, final copy'
fails_at 'step 7, proof' 'fail rsync *nc -i*' 7; restored 'step 7, proof'
fails_at 'step 8, daemon-reload' 'fail-once systemctl daemon-reload' 8; restored 'step 8, daemon-reload'
fails_at 'step 8, mount' 'fail systemctl start home-saidler-repos.mount' 8; restored 'step 8, mount'
eq 'step 8, mount: the marker is off the 4TB copy' no "$(yes_if test -e "$DEST/$MARKER")"
fails_at 'step 8, check' 'fail systemctl start repos-mounted.service' 8; restored 'step 8, check'
: > "$T/sim/ctl"; rm_ seed && rm_ cutover
eq 'after a restore, seed and cutover work' '0 /dev/mapper/4tb[/repos]' "$? $(mounted)"

# In step 9 the copy is proven and mounted. A service that does not start is
# reported and does not undo the move.
for unit in docker.service cron.service user@1000.service; do
  ready; ctl "fail systemctl start $unit"; rm_ cutover; rc=$?
  eq "step 9, $unit does not start: failure, named in the status" '1 yes' "$rc $(yes_if grep -q "^DEGRADED .*$unit" "$STATE_DIR/status")"
  eq "step 9, $unit does not start: the 4TB tree stays, the original is untouched" "/dev/mapper/4tb[/repos] degraded 4tb $SNAP" \
    "$(mounted) $(state op) $(state tree) $(snap "$PREMOVE")"
  rm_ verify; eq "step 9, $unit does not start: verify fails" 1 "$?"
  : > "$T/sim/ctl"; rm_ resume; rc=$?; rm_ verify
  eq "step 9, $unit does not start: resume finishes, verify passes" '0 0 complete' "$rc $? $(state op)"
done
ready; ctl 'fail systemctl --user start borg.service'; rm_ cutover
eq 'step 9, borg does not start: failure, the move stays' '1 yes degraded' "$? $(yes_if grep -q 'cannot start borg.service' "$LOG") $(state op)"
rm_ rollback
eq 'step 9, degraded: a rollback is possible' '1 premove' "$? $(state tree)"

# Only a missing vault undoes the move here. Services may already have written to
# the 4TB tree, so the original comes back with that work, and what the work
# replaced is kept.
fails_at 'step 9, vault' 'vault-gone systemctl start user@1000.service' 9 'RESTORE INCOMPLETE'
eq 'step 9, vault: the original directory is back' "$(cut -d: -f2 "$STATE_DIR/premove.id") no" "$(stat -c %i "$LIVE") $(yes_if test -e "$PREMOVE")"
eq 'step 9, vault: work done meanwhile is there' '2 edited' "$(grep -c work "$VAULT/written-by-borg") $(cat "$VAULT/note.md")"
eq 'step 9, vault: the replaced original is kept' original "$(cat "$DISPLACED/scottidler/obsidian/note.md")"
eq 'step 9, vault: no marker, fstab as before' 'no yes' "$(yes_if test -e "$LIVE/$MARKER") $(yes_if cmp "$T/etc/fstab" "$W/fstab.before")"
eq 'step 9, vault: syncthing stays masked without its vault' 'yes no' "$(yes_if test -L "$T/etc/systemd/user/syncthing.service") $(yes_if test -e "$T/sim/user/syncthing.service")"
: > "$T/sim/ctl"; mkdir "$VAULT/.stfolder"; rm_ resume
eq 'step 9, vault: resume finishes once the vault is back' "0 0 $ALL_ACTIVE" "$? $(guards) $(active)"
}

test_signals() {
echo "=== signals ==="
ready; ctl 'term rsync *--delete -- *'; rm_ cutover; rc=$?
eq 'SIGTERM during the final copy: exit 1' '1 yes' "$rc $(status_has 'stopped by a signal')"
restored 'SIGTERM'
ready; ctl 'term mv --no-copy*'; rm_ cutover
restored 'SIGTERM during the rename and again during the restore'
}

test_restore() {
echo "=== a restore action that fails ==="
ready; ctl 'fail chattr +i*' 'fail systemctl start docker.service'; rm_ cutover; rc=$?
eq 'restore: goes on past the failure' 'yes yes' "$(yes_if test -e "$T/sim/system/cron.service") $(yes_if test -d "$VAULT/.stfolder")"
eq 'restore: reports it' '1 yes restore' "$rc $(status_has 'RESTORE INCOMPLETE') $(state op)"
: > "$T/sim/ctl"; rm_ resume
restored 'resume after an incomplete restore'
ready; ctl 'fail chattr +i*' 'fail mv --no-copy*premove */repos'; rm_ cutover; rc=$?
eq 'rename back fails: status, premove intact' "1 yes $SNAP" "$rc $(status_has 'RESTORE INCOMPLETE') $(snap "$PREMOVE")"
eq 'rename back fails: login works, syncthing, docker and cron stay down' 'user@1000.service' "$(active | tr ' ' '\n' | grep -E 'user@|syncthing|docker|cron.service')"
: > "$T/sim/ctl"; rm_ resume; rc=$?
eq 'rename back fails: resume finishes' 0 "$rc"
restored 'rename back fails, resumed'
# The check fails after the mount, and the unmount fails too. The login that is
# allowed then starts borg on the 4TB tree.
ready; ctl 'fail systemctl start repos-mounted.service' 'fail umount *'; rm_ cutover; rc=$?
eq 'restore fails with the 4TB tree mounted: the state records writers before the login' '1 4tb 1 yes' \
  "$rc $(state tree) $(state writers) $(yes_if test -e "$T/sim/system/user@1000.service")"
echo late > "$LIVE/work"
ctl 'fail systemctl start repos-mounted.service'; rm_ resume; rc=$?
eq 'restore fails with the 4TB tree mounted, then resume fails: the work of the login survives' '1  late restored' \
  "$rc $(mounted) $(cat "$LIVE/work") $(state op)"
}

test_resume() {
echo "=== resume after a kill ==="
killed_at() { # killed_at <label> <ctl line>
  ready; ctl "$2"; rm_ cutover; [ "$?" = 137 ] || die "not killed: $1"
  : > "$T/sim/ctl"
}
killed_at 'kill in step 3' 'kill systemctl stop user@1000.service'; rm_ resume; restored 'kill in step 3'
killed_at 'kill between the rename and the next state write' 'kill-after mv --no-copy*'
eq 'kill after the rename: the state names the original' 'premove no' "$(state tree) $(yes_if test -e "$LIVE")"
rm_ resume; restored 'kill after the rename'
killed_at 'power loss after the rename' 'kill-after mv --no-copy*'; mkdir "$LIVE"; reboot; echo stray > "$LIVE/new"; rm_ resume
eq 'power loss after the rename: files created at boot are set aside and named' '0 stray yes' "$? $(cat "$LIVE.stray.1/new") $(status_has "Merge by hand: $LIVE.stray.1")"
restored 'power loss after the rename'
killed_at 'kill in the final copy' 'kill rsync *--delete -- *'; rm_ resume; restored 'kill in the final copy'
killed_at 'power loss in the proof' 'kill rsync *nc -i*'; reboot
eq 'power loss in the proof: docker stays down, nothing is mounted' 'no ' "$(yes_if test -e "$T/sim/system/docker.service") $(mounted)"
rm_ resume; restored 'power loss in the proof'

finished_move() { # finished_move <label>
  eq "$1: resume finishes the move" '/dev/mapper/4tb[/repos] complete 4tb' "$(mounted) $(state op) $(state tree)"
  rm_ verify
  eq "$1: verify passes" 0 "$?"
}
killed_at 'kill after the fstab edit' 'kill systemctl daemon-reload'
eq 'kill after the fstab edit: the state already names the copy' 4tb "$(state tree)"
rm_ resume; finished_move 'kill after the fstab edit'
killed_at 'power loss after the fstab edit' 'kill systemctl daemon-reload'; reboot
echo 'after the boot' > "$LIVE/work"
rm_ resume; finished_move 'power loss after the fstab edit'
eq 'power loss after the fstab edit: work done after the boot survives' 'after the boot' "$(cat "$LIVE/work")"
killed_at 'power loss, failed resume' 'kill systemctl daemon-reload'; reboot
echo 'after the boot' > "$LIVE/work"; ctl 'fail-once systemctl start repos-mounted.service'; rm_ resume; rc=$?
eq 'power loss, failed resume: the original is back with the work' '1  after the boot restored' "$rc $(mounted) $(cat "$LIVE/work") $(state op)"
killed_at 'kill in step 9' 'kill systemctl start docker.service'; echo late > "$LIVE/work"; rm_ resume
finished_move 'kill in step 9'
eq 'kill in step 9: work survives' late "$(cat "$LIVE/work")"
ready; ctl 'fail systemctl start home-saidler-repos.mount' 'kill-after systemctl --global unmask*'; rm_ cutover
eq 'kill during a restore' 137 "$?"; : > "$T/sim/ctl"; rm_ resume; restored 'kill during a restore'
}

test_rollback() {
echo "=== rollback ==="
moved
kept="$(cat "$PREMOVE/org/upstream/file" "$PREMOVE/org/clone/two")"
echo changed > "$LIVE/org/upstream/file"; git -C "$LIVE/org/upstream" commit -qam later
unlink "$LIVE/org/clone/two"; mkdir "$LIVE/new"; echo new > "$LIVE/new/file"; new_repo "$LIVE/org/young"
echo '# mine' >> "$T/etc/fstab"
rm_ rollback; rc=$?
eq 'rollback: exit 0, not mounted' '0 ' "$rc $(mounted)"
eq 'rollback: a new repo came along' yes "$(yes_if git -C "$LIVE/org/young" rev-parse HEAD)"
eq 'rollback: a new file came along, a deleted file is gone' 'new no' "$(cat "$LIVE/new/file") $(yes_if test -e "$LIVE/org/clone/two")"
eq 'rollback: replaced and deleted originals are kept' "$kept" "$(cat "$DISPLACED/org/upstream/file" "$DISPLACED/org/clone/two")"
# borg wrote again after the restart, so compare without the vault.
eq 'rollback: the tree equals the 4TB tree' '' "$(rsync -aHAXnc -i --delete --exclude=/scottidler/obsidian "$DEST/" "$LIVE/" | grep -v '^\.d\.\.t\.* \./$')"
eq 'rollback: no marker in either tree' 'no no' "$(yes_if test -e "$LIVE/$MARKER") $(yes_if test -e "$DEST/$MARKER")"
cat "$W/fstab.before" > "$W/want"; printf '\n# mine\n' >> "$W/want"
eq 'rollback: an fstab edit made since survives' yes "$(yes_if cmp "$W/want" "$T/etc/fstab")"
eq 'rollback: crypttab, guards and services as before' "yes 0 $ALL_ACTIVE" "$(yes_if cmp "$T/etc/crypttab" "$W/crypttab.before") $(guards) $(active)"

moved; sed -i "s|^$DEST $LIVE none bind,|$DEST\t$LIVE/  none  noatime,bind,|" "$T/etc/fstab"; rm_ verify
eq 'fstab line spaced anew, with an option: verify passes' 0 "$?"
rm_ rollback; rc=$?; echo newer > "$LIVE/new"; reboot
eq 'fstab line spaced anew: the rollback takes it out, a boot mounts nothing' '0  newer' "$rc $(mounted) $(cat "$LIVE/new")"
moved; echo "/other $LIVE none bind 0 0" >> "$T/etc/fstab"; rm_ rollback; rc=$?
eq 'another fstab entry for the tree: rollback refused before any change' "1 yes $ALL_ACTIVE" "$rc $(status_has 'has another entry') $(active | sed 's/repos-mounted.service //')"

moved; touch -r "$LIVE/org/upstream/file" "$W/when"; echo ONE > "$LIVE/org/upstream/file"; touch -r "$W/when" "$LIVE/org/upstream/file"; rm_ rollback
eq 'rollback: a change with the same size and mtime comes along' '0 ONE' "$? $(cat "$LIVE/org/upstream/file")"
moved; mkdir "$T/elsewhere"; ln -s "$T/elsewhere" "$DISPLACED"; echo changed > "$LIVE/org/upstream/file"; rm_ rollback
eq 'rollback: a link at the backup path is not used' '0 0 one' "$? $(find "$T/elsewhere" -mindepth 1 | wc -l) $(cat "$DISPLACED.2/org/upstream/file")"
moved; before="$(snap "$PREMOVE")"; mkdir "$W/emptied"; find "$DEST" -mindepth 1 -maxdepth 1 ! -name "$MARKER" -exec mv -t "$W/emptied" {} +; rm_ rollback; rc=$?
eq 'rollback: a 4TB tree that holds only the marker counts as empty' "1 yes $before" "$rc $(status_has 'source is empty') $(snap "$PREMOVE")"

# Room for the bytes, but not for the blocks of many small files.
moved; mkdir "$LIVE/many"; for n in $(seq 2000); do echo > "$LIVE/many/$n"; done
fallocate -l $(( $(df -B1 --output=avail "$T" | tail -n 1) - 1024 * 1024 * 1024 - 8 * 1024 * 1024 )) "$T/ballast"; rm_ rollback; rc=$?
eq 'rollback: small files count as whole blocks' '1 yes no' "$rc $(status_has 'not enough space on the root disk') $(yes_if test -e "$PREMOVE/many")"

# The copy fails, and then the way forward too.
moved; ctl 'fail rsync *--backup-dir*' 'fail systemctl start home-saidler-repos.mount'; rm_ rollback; rc=$?
eq 'rollback and recovery fail: login works, docker, cron and syncthing stay down' '1 4tb user@1000.service' \
  "$rc $(state tree) $(active | tr ' ' '\n' | grep -E 'user@|syncthing|docker.service|cron.service')"
: > "$T/sim/ctl"; rm_ resume; rc=$?; rm_ verify
eq 'rollback and recovery fail: resume puts the 4TB tree back in service' '0 0' "$rc $?"

moved; truncate -s 3G "$LIVE/huge"; before="$(snap "$PREMOVE")"; rm_ rollback; rc=$?
eq 'rollback without room: aborts' '1 yes' "$rc $(status_has 'not enough space on the root disk')"
eq 'rollback without room: nothing written' "$before no" "$(snap "$PREMOVE") $(yes_if test -e "$DISPLACED")"
eq 'rollback without room: the 4TB tree is back in service' '/dev/mapper/4tb[/repos] complete 4tb' "$(mounted) $(state op) $(state tree)"
unlink "$LIVE/huge"; rm_ verify
eq 'rollback without room: verify passes' 0 "$?"

moved; echo changed > "$LIVE/org/upstream/file"; ctl 'kill-after rsync *--backup-dir*'; rm_ rollback
eq 'kill during a rollback' '137 rollback 4tb' "$? $(state op) $(state tree)"
reboot
eq 'power loss during a rollback: nothing is mounted at boot, docker is down' ' no' "$(mounted) $(yes_if test -e "$T/sim/system/docker.service")"
rm_ resume; rc=$?
eq 'power loss during a rollback: resume finishes it' '0 changed restored premove' "$rc $(cat "$LIVE/org/upstream/file") $(state op) $(state tree)"
eq 'power loss during a rollback: the replaced original is kept' one "$(cat "$DISPLACED/org/upstream/file")"

moved; echo first > "$LIVE/org/upstream/file"; ctl 'fail rsync *nc -i*'; rm_ rollback; rc=$?
eq 'rollback, proof fails: the 4TB tree is back in service' '1 /dev/mapper/4tb[/repos] first' "$rc $(mounted) $(cat "$LIVE/org/upstream/file")"
: > "$T/sim/ctl"; echo second > "$LIVE/org/upstream/file"; rm_ rollback
eq 'second rollback: the first original is not overwritten' '0 one first' "$? $(cat "$DISPLACED/org/upstream/file") $(cat "$DISPLACED.2/org/upstream/file")"
}

test_no_copy() {
echo "=== rollback --no-copy ==="
moved; echo newer > "$LIVE/org/upstream/file"
echo yes | rm_ rollback --no-copy; rc=$?
eq 'no-copy, not confirmed: nothing changes' '1 /dev/mapper/4tb[/repos] complete' "$rc $(mounted) $(state op)"
echo 'LOSE WORK' | rm_ rollback --no-copy; rc=$?
eq 'no-copy: says that work is lost' yes "$(yes_if grep -q 'is LOST unless pushed' "$T/sim/out")"
eq 'no-copy: exit 0, the original as it was' '0  one' "$rc $(mounted) $(cat "$LIVE/org/upstream/file")"
WITHOUT_SYNCTHING="${ALL_ACTIVE/syncthing.service /}"
held() { echo "$(yes_if test -L "$T/etc/systemd/user/syncthing.service") $(yes_if test -e "$T/sim/user/syncthing.service") $(state syncthing)"; }
eq 'no-copy: services run, but not syncthing' "$WITHOUT_SYNCTHING yes no held" "$(active) $(held)"
release='systemctl --global unmask syncthing.service'
eq 'no-copy: the status says why and names the command that releases syncthing' 'yes yes' \
  "$(status_has 'syncthing stays MASKED') $(status_has "sudo $release && systemctl --user daemon-reload && systemctl --user start syncthing.service")"
reboot; eq 'no-copy: syncthing stays masked across a boot' 'yes no held' "$(held)"
rm_ resume; eq 'no-copy: a later resume does not release syncthing' '0 yes no held' "$? $(held)"
rm_ preflight; eq 'no-copy: preflight refuses while syncthing is held' '1 yes yes no held' "$? $(status_has 'syncthing is held') $(held)"
rm_ cutover; eq 'no-copy: a cutover does not release syncthing' '1 yes no held' "$? $(held)"
"$T"/bin/systemctl --global unmask syncthing.service; "$T"/bin/systemctl --user start syncthing.service
rm_ preflight; rm_ seed
eq 'no-copy: a later seed does not overwrite the newer 4TB tree' '1 newer' "$? $(cat "$DEST/org/upstream/file")"
mv "$DEST" "$DISK/kept"; rm_ seed && rm_ cutover
eq 'no-copy: after the release and a new copy, a cutover works and syncthing runs' '0 no yes free' "$? $(held)"

moved; ctl 'kill systemctl stop user@1000.service'; echo 'LOSE WORK' | rm_ rollback --no-copy
eq 'no-copy, killed: the choice is on disk' '137 rollback no held' "$? $(state op) $(state copy) $(state syncthing)"
: > "$T/sim/ctl"; detach "$LIVE"; detach "$DISK"; rm_ resume
eq 'no-copy, killed, disk dead: resume finishes it, syncthing stays masked' "0 restored one $WITHOUT_SYNCTHING yes no held" \
  "$? $(state op) $(cat "$LIVE/org/upstream/file") $(active) $(held)"
moved; ctl 'hup systemctl stop user-1000.slice'; echo 'LOSE WORK' | rm_ rollback --no-copy
eq 'no-copy: a hangup when the sessions end does not stop it' '0 restored' "$? $(state op)"
moved; ctl 'fail systemctl daemon-reload'; echo 'LOSE WORK' | rm_ rollback --no-copy
eq 'no-copy fails: not turned back to the 4TB tree, login works, syncthing stays masked' '1 yes rollback no yes yes no held' \
  "$? $(status_has 'rollback --no-copy did not finish') $(state op) $(state copy) $(yes_if test -e "$T/sim/system/user@1000.service") $(held)"
: > "$T/sim/ctl"; ctl 'fail systemctl start docker.service'; rm_ resume
eq 'no-copy, incomplete restore: syncthing stays masked' '1 restore yes no held' "$? $(state op) $(held)"
: > "$T/sim/ctl"; rm_ resume
eq 'no-copy, incomplete restore, then resume: syncthing stays masked' '0 restored yes no held' "$? $(state op) $(held)"

# A boot without the 4TB disk: the guards hold docker, borg, cortex and syncthing down.
moved; detach "$LIVE"; detach "$DISK"; reboot
eq 'no-copy, disk dead at boot: the guards held the services down' 'anacron.timer cron.service docker.socket user@1000.service ' "$(active)"
echo 'LOSE WORK' | rm_ rollback --no-copy
eq 'no-copy, disk dead at boot: what ran at the cutover runs again' "0 $WITHOUT_SYNCTHING caddy once" "$? $(active) $(find "$T/sim/containers" -type f -printf '%f\n' | sort | xargs)"

moved; echo newer > "$LIVE/org/upstream/file"; ctl 'fail rsync *nc -i*'; rm_ rollback; : > "$T/sim/ctl"
eq 'partial rollback: still recorded with the 4TB tree back in service' 'partial complete' "$(state mirror) $(state op)"
echo 'LOSE WORK' | rm_ rollback --no-copy
eq 'partial rollback, then no-copy: warns that the original is part old, part new' '0 yes' "$? $(yes_if grep -q 'part old, part new' "$T/sim/out")"
}

test_swap() {
echo "=== repos-swap: the cutover without ending a session ==="
swap() { ( ulimit -f 65536; exec setsid -w env REPOS_MOVE_TEST_ROOT="$T" REPOS_MOVE_TEST_WAIT=3 "$HERE/repos-swap" > "$T/sim/out" 2>&1 ); }
ready; unlink "$T/sim/borg-writes"
echo stale > "$DEST/stale"; echo late > "$LIVE/org/late"
( cd "$LIVE/org" && exec sleep 60 ) & holder=$!
swap; rc=$?
eq 'swap: exit 0 and status' '0 yes' "$rc $(status_has '^OK swap')"
eq 'swap: a program inside the tree still runs' yes "$(yes_if kill -0 "$holder")"
eq 'swap: no session is stopped' '0 0' "$(calls 'systemctl.*stop user') $(calls ' mask user@')"
eq 'swap: mounted from the 4TB disk' '/dev/mapper/4tb[/repos]' "$(mounted)"
eq 'swap: late work is there, stale files are not' 'late no' "$(cat "$LIVE/org/late") $(yes_if test -e "$LIVE/stale")"
eq 'swap: the original is set aside whole' yes "$(yes_if diff -r --no-dereference -x "$MARKER" "$PREMOVE" "$LIVE")"
eq 'swap: everything runs again' "${ALL_ACTIVE/docker.socket /docker.socket repos-mounted.service }" "$(active)"
rm_ verify; eq 'swap: verify passes' 0 "$?"
kill "$holder"; wait "$holder" 2>/dev/null
for at in 'rsync *' 'systemctl daemon-reload*' 'mv *repos.premove*' 'chattr +i*' 'systemctl start home-saidler-repos.mount*'; do
  ready; unlink "$T/sim/borg-writes"; ctl "fail-once $at"; swap
  eq "swap, $at fails: exit 1, status says restored" '1 yes' "$? $(status_has 'RESTORED')"
  restored "swap, $at fails"
done
}

test_lock() {
echo "=== lock ==="
fresh; mkdir -p "$STATE_DIR"; exec 8> "$STATE_DIR/lock"; flock 8; rm_ preflight
eq 'lock: a second run is refused' '2 yes' "$? $(yes_if grep -q 'another repos-move runs' "$T/sim/out")"
flock -u 8; exec 8>&-
}

GROUPS_ALL=(safety preflight seed cutover proof busy steps signals restore resume rollback no_copy swap lock)
[ $# -gt 0 ] || set -- "${GROUPS_ALL[@]}"
for group in "$@"; do
  declare -F "test_$group" > /dev/null || die "no such group: $group (${GROUPS_ALL[*]})"
  "test_$group"
done
eq 'all cases: syncthing never started without the vault' no "$(yes_if test -e "$W/disaster")"
eq 'all cases: no stub was called for a path outside the scratch root' no "$(yes_if test -e "$W/outside")"

detach "$LIVE"; detach "$DISK"; detach "$T"
echo
printf 'passed: %s  failed: %s\n' "$pass" "$fail"
[ "$fail" = 0 ]
