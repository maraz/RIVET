#!/usr/bin/env bash
# Run HOWTO.md step 7: boot what is installed on the disk, in QEMU, from the build directory.
#
# usage: ./boot-step.sh [--work DIR] [--locked | --shell]
#
# - Shows which versions are installed and the partitions with their type UUIDs, then boots.
#   You are logged in as root automatically; leave with "poweroff -f" or Ctrl-a x.
# - --locked boots with the locked U-Boot (no countdown, no prompt; if nothing verifies it resets
#   again and again: leave with Ctrl-a x).
# - --shell boots nothing. It opens a bash in the build directory with P and install_primary set
#   as in HOWTO.md step 1, so the commands of steps 8 and 9 and README section 6 work as written.
#   Leave it with exit.
# - --work DIR uses another build directory than <repository>/work.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORK=$REPO/work
MODE=boot
while [ $# -gt 0 ]; do
  case $1 in
    --work) WORK=$(realpath -m "$2"); shift 2 ;;
    --locked) MODE=locked; shift ;;
    --shell) MODE=shell; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done
die() { printf 'FAILED: %s\n' "$*" >&2; exit 1; }

[ -d "$WORK" ] || die "$WORK does not exist: run ./prep-steps.sh first"
cd "$WORK"
# The documents use P=../alpine-ibd-scripts from <repository>/work; elsewhere use the full path.
if [ "$WORK" = "$REPO/work" ]; then P=../alpine-ibd-scripts; else P=$REPO/alpine-ibd-scripts; fi
INSTALL_PRIMARY='install_primary() { mcopy -o -i boot.fat "$1" ::/primary.itb && $P/part.sh write boot boot.fat; }'

if [ "$MODE" = shell ]; then
  rc=$(mktemp)
  {
    echo '[ -f ~/.bashrc ] && . ~/.bashrc'
    printf 'cd %q && P=%q\n' "$WORK" "$P"
    echo "$INSTALL_PRIMARY"
    echo 'PS1="(rivet) $PS1"'
    printf 'rm -f %q\n' "$rc"
    echo 'echo "In $PWD with P=$P and install_primary() set (HOWTO.md step 1). Leave with exit."'
  } > "$rc"
  exec bash --rcfile "$rc" -i
fi

UBOOT=u-boot/u-boot.bin
[ "$MODE" = locked ] && UBOOT=u-boot-locked/u-boot.bin
for f in control.dtb disk.img "$UBOOT"; do
  [ -e "$f" ] || die "$WORK/$f is missing: run ./prep-steps.sh first (HOWTO.md steps 1-5)"
done

# Which build is each boot image on the disk? (read from disk.img, not from the boot.fat copy)
B=$(( $("$P/part.sh" start boot) * 512 ))
installed() {
  local h
  mtype -i "disk.img@@$B" "::/$1" > /dev/null 2>&1 || { echo "none"; return; }
  h=$(mtype -i "disk.img@@$B" "::/$1" | sha256sum | cut -d' ' -f1)
  sha256sum out/*.itb 2>/dev/null | awk -v h="$h" '$1 == h {print $2; f=1} END {if (!f) print "unknown image"}'
}
PRIMARY=$(installed primary.itb)
FALLBACK=$(installed fallback.itb)
[ "$PRIMARY" != none ] || die "no primary.itb on the disk: run ./image-steps.sh 6 first (HOWTO.md step 6)"
TABLE=$("$P/part.sh" table | sed 's/^/     /')

cat <<EOF
== Step 7: booting $WORK/disk.img with $UBOOT ($(strings "$UBOOT" | grep -m1 '^U-Boot 20' || echo '?'))
   primary.itb:  $PRIMARY
   fallback.itb: $FALLBACK
   Partitions (root and verity types from the Discoverable Partitions Specification):
$TABLE
   Logged in as root automatically. Things to try:
     grep IMAGE /etc/os-release      IMAGE_ID=alpine-ibd, IMAGE_VERSION=<n>
     mount | head -1                 /dev/root on / type erofs (ro,...)
     touch /usr/x                    Read-only file system
     cat /proc/cmdline               the signed command line, with the dm-verity root hash
   Leave with: poweroff -f   (or Ctrl-a x at any time)

EOF
UBOOT=$UBOOT exec "$P/qemu-run.sh" control.dtb
