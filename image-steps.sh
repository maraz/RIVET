#!/usr/bin/env bash
# Run HOWTO.md steps 6 and 8: build version 1 and install it in slot A, then build version 2,
# install it in slot B and keep version 1 as fallback. Needs steps 1-5 (./prep-steps.sh).
#
# usage: ./image-steps.sh [--work DIR] [STEP ...]     STEP: 6 8 (default: both)
#
# - Run it in your own terminal: building a version needs sudo, asked for once.
# - To see version 1 boot on its own (step 7), run "./image-steps.sh 6", boot, then
#   "./image-steps.sh 8". Running both ends in the step 8 layout that steps 9 and 10 expect.
# - A version already built (out/image-N.itb, out/root-N.erofs, out/root-N.verity) is not built
#   again: a new build changes its root hash. Delete those files to rebuild it. Installing it on
#   the disk is always done again, and read back.
# - Command output goes to <work>/logs/image-step-N.log; the end of the log is shown on failure.
# - --work DIR uses another build directory than <repository>/work (the tests use that one).
set -euo pipefail

V2_LINE="This is image version 2."

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
P=$REPO/alpine-ibd-scripts
WORK=$REPO/work
STEPS=()
while [ $# -gt 0 ]; do
  case $1 in
    --work) WORK=$(realpath -m "$2"); shift 2 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    6|8) STEPS+=("$1"); shift ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done
[ ${#STEPS[@]} -gt 0 ] || STEPS=(6 8)

LOG=/dev/null
say()  { printf '%s\n' "$*"; }
skip() { say "   skipped: $*"; }
die()  { say "FAILED: $*" >&2; exit 1; }
# run CMD...: append its output to the step log; on failure show the end of the log and stop.
run() {
  printf '\n$ %s\n' "$*" >> "$LOG"
  if ! "$@" >> "$LOG" 2>&1; then
    tail -n 25 "$LOG" >&2
    die "$* (full log: $LOG)"
  fi
}
step() {
  LOG=$WORK/logs/image-step-$1.log
  say "== Step $1: $2 (log: $LOG)"
  : > "$LOG"
}
SUDO_OK=
need_sudo() {
  [ -n "$SUDO_OK" ] && return
  say "   sudo may ask for your password ..."
  sudo -v || die "sudo needs your password: run this script in your own terminal"
  SUDO_OK=1
}

# The walk-through's install_primary, and read-back checks on disk.img.
install_primary() { mcopy -o -i boot.fat "$1" ::/primary.itb && "$P/part.sh" write boot boot.fat; }
fat_file_is() {      # fat_file_is NAME FILE: ::/NAME on the disk's boot partition equals FILE
  local b=$(( $("$P/part.sh" start boot) * 512 ))
  cmp -s <(mtype -i "disk.img@@$b" "::/$1" 2>/dev/null) "$2"
}
partition_holds() {  # partition_holds PARTITION FILE
  local n; n=$(stat -c %s "$2")
  cmp -s <(dd if=disk.img bs=512 skip="$("$P/part.sh" start "$1")" count=$(( (n + 511) / 512 )) \
           status=none | head -c "$n") "$2"
}
built() { [ -s "out/image-$1.itb" ] && [ -s "out/root-$1.erofs" ] && [ -s "out/root-$1.verity" ]; }

# -- preconditions: steps 1-5 ---------------------------------------------------------------------
[ -d "$WORK" ] || die "$WORK does not exist: run ./prep-steps.sh first"
cd "$WORK"
for f in rootfs/usr/lib/os-release linux/arch/riscv/boot/Image base.dtb keys/dev.key control.dtb \
         disk.img boot.fat; do
  [ -e "$f" ] || die "$WORK/$f is missing: run ./prep-steps.sh first (HOWTO.md steps 1-5)"
done
for t in mkimage mkfs.erofs veritysetup fdtput gzip mcopy mtype sfdisk sudo; do
  command -v "$t" > /dev/null || die "missing tool: $t (HOWTO.md step 0)"
done
mkdir -p logs

# -- the steps ------------------------------------------------------------------------------------
step6() {
  step 6 "version 1 in slot A"
  if built 1; then
    skip "version 1 is built (out/image-1.itb, root-1.erofs, root-1.verity)"
  else
    # rootfs/ is shared: once step 8 has added its motd line, version 1 would carry it too.
    ! grep -qxF "$V2_LINE" rootfs/etc/motd ||
      die "rootfs/etc/motd already has version 2's line; remove it first:
       sudo sed -i '/^This is image version 2\.\$/d' $WORK/rootfs/etc/motd"
    need_sudo
    say "   building version 1 (EROFS, verity, signed FIT) ..."
    run sudo "$P/build-image.sh" 1 a
    built 1 || die "build-image.sh left no complete version 1 (log: $LOG)"
  fi
  run install_primary out/image-1.itb
  run "$P/part.sh" write root-a out/root-1.erofs
  run "$P/part.sh" write verity-a out/root-1.verity
  fat_file_is primary.itb out/image-1.itb && partition_holds root-a out/root-1.erofs &&
    partition_holds verity-a out/root-1.verity || die "disk.img does not read back as version 1 in slot A"
  say "   ok: primary.itb = version 1; slot A holds root-1 and its hash tree"
}

step8() {
  step 8 "version 2 in slot B, version 1 as fallback"
  built 1 || die "version 1 is not built: run step 6 first"
  if built 2; then
    skip "version 2 is built (out/image-2.itb, root-2.erofs, root-2.verity)"
  else
    [ ! -L rootfs/etc/motd ] || die "rootfs/etc/motd is a symlink; refusing to write through it as root"
    need_sudo
    if grep -qxF "$V2_LINE" rootfs/etc/motd; then
      skip "rootfs/etc/motd already ends with \"$V2_LINE\""
    else
      echo "$V2_LINE" | run sudo tee -a rootfs/etc/motd
    fi
    say "   building version 2 (EROFS, verity, signed FIT) ..."
    run sudo "$P/build-image.sh" 2 b
    built 2 || die "build-image.sh left no complete version 2 (log: $LOG)"
  fi
  run "$P/part.sh" write root-b out/root-2.erofs
  run "$P/part.sh" write verity-b out/root-2.verity
  run mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb
  run install_primary out/image-2.itb
  fat_file_is primary.itb out/image-2.itb && fat_file_is fallback.itb out/image-1.itb &&
    partition_holds root-b out/root-2.erofs && partition_holds verity-b out/root-2.verity &&
    partition_holds root-a out/root-1.erofs && partition_holds verity-a out/root-1.verity ||
    die "disk.img does not read back as the step 8 layout"
  say "   ok: primary.itb = version 2 (slot B), fallback.itb = version 1 (slot A)"
}

for s in "${STEPS[@]}"; do "step$s"; done
say "== Done. Boot it: cd $WORK && $P/qemu-run.sh control.dtb   (quit with Ctrl-a x)"
say "   Then HOWTO.md step 9 (checks by hand) or step 10 (python3 tests/run_all.py)."
