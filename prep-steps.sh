#!/usr/bin/env bash
# Run HOWTO.md steps 1-5: build directory, kernel, U-Boot (standard and locked), Alpine root
# tree, disk, device trees and signing key. Step 0 (packages) and steps 6 onwards stay manual.
#
# usage: ./prep-steps.sh [--work DIR] [STEP ...]     STEP: 1 2 3 4 5 (default: all)
#
# - Run it from a clone of this repository (that clone is step 1's fetch) in your own terminal:
#   step 4 asks for your sudo password once.
# - Re-running is safe. Work whose output already exists is skipped, so after a failure just run
#   it again. Delete an output to redo it. The signing key and an existing disk.img are never
#   replaced: images signed with the key, and versions installed on the disk, would be lost.
# - Command output goes to <work>/logs/prep-step-N.log; the end of the log is shown on failure.
# - --work DIR builds somewhere other than <repository>/work (the tests use <repository>/work).
set -euo pipefail

LINUX_TAG=v6.18.65
UBOOT_TAG=v2026.10
ALPINE_URL=https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/riscv64
ALPINE_TAR=alpine-minirootfs-3.24.4-riscv64.tar.gz
ALPINE_KEY=https://alpinelinux.org/keys/ncopa.asc
CROSS=riscv64-linux-gnu-

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
P=$REPO/alpine-ibd-scripts
WORK=$REPO/work
STEPS=()
while [ $# -gt 0 ]; do
  case $1 in
    --work) WORK=$(realpath -m "$2"); shift 2 ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    [1-5]) STEPS+=("$1"); shift ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done
[ ${#STEPS[@]} -gt 0 ] || STEPS=(1 2 3 4 5)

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
  LOG=$WORK/logs/prep-step-$1.log
  say "== Step $1: $2 (log: $LOG)"
  : > "$LOG"
}

# -- a build directory the later steps can use ------------------------------------------------
# Refused now rather than after the downloads and builds: kbuild (steps 2-3) stops on a space or
# colon in its source path; swtpm (qemu-run.sh: step 5 and every boot) splits its options at
# commas, and its socket path must fit in 107 bytes (sun_path is 108, with the final NUL).
case $WORK in *[[:space:]:,]*) die "build directory '$WORK': the path must not contain spaces, colons or commas" ;; esac
SOCK=$WORK/tpm/swtpm-sock
SOCK_LEN=$(printf %s "$SOCK" | wc -c)
[ "$SOCK_LEN" -le 107 ] || die "build directory '$WORK' is too long: swtpm's socket $SOCK would be $SOCK_LEN bytes (at most 107)"

# -- tools from HOWTO.md step 0 -----------------------------------------------------------------
missing=()
for t in git make gcc bison flex bc ${CROSS}gcc qemu-system-riscv64 swtpm swtpm_ioctl dtc fdtput \
         fdtoverlay mkimage veritysetup mkfs.erofs mcopy mkfs.vfat sfdisk openssl curl gpg gpgv \
         sha256sum python3 sudo; do
  command -v "$t" > /dev/null || missing+=("$t")
done
[ ${#missing[@]} -eq 0 ] || die "missing tools: ${missing[*]} (install them as in HOWTO.md step 0)"

# -- the steps ----------------------------------------------------------------------------------
step1() {   # build directory (the repository itself is already here)
  mkdir -p "$WORK/logs"
  step 1 "build directory $WORK"
  say "   ok"
}

step2() {   # kernel: tinyconfig + fragment, dm-verity and dm-init built in, no modules
  step 2 "Linux $LINUX_TAG"
  cd "$WORK"
  if [ -d linux ]; then
    skip "linux/ exists ($(git -C linux describe --tags 2>/dev/null || echo 'no tag'))"
  else
    say "   cloning (a few hundred MB) ..."
    run git clone --depth 1 -b "$LINUX_TAG" https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git
  fi
  if [ -f linux/arch/riscv/boot/Image ]; then
    skip "linux/arch/riscv/boot/Image exists"
  else
    say "   building (a few minutes) ..."
    cd linux
    run make ARCH=riscv CROSS_COMPILE=$CROSS tinyconfig
    run scripts/kconfig/merge_config.sh -m .config "$P/kernel-min.config"
    run make ARCH=riscv CROSS_COMPILE=$CROSS olddefconfig
    run make ARCH=riscv CROSS_COMPILE=$CROSS -j"$(nproc)" Image
    cd ..
  fi
}

build_uboot() {   # build_uboot DIR FRAGMENT...
  local dir=$1; shift
  ( cd "$dir"
    run make qemu-riscv64_smode_defconfig
    run scripts/kconfig/merge_config.sh -m .config "$@"
    run make CROSS_COMPILE=$CROSS olddefconfig
    run make CROSS_COMPILE=$CROSS -j"$(nproc)" )
}

step3() {   # U-Boot: verified and measured boot; then the locked build
  step 3 "U-Boot $UBOOT_TAG, standard and locked"
  cd "$WORK"
  if [ -d u-boot ]; then
    skip "u-boot/ exists ($(strings u-boot/u-boot.bin 2>/dev/null | grep -m1 '^U-Boot 20' || echo 'not built'))"
  else
    run git clone --depth 1 -b "$UBOOT_TAG" https://github.com/u-boot/u-boot
  fi
  if [ -f u-boot/u-boot.bin ]; then
    skip "u-boot/u-boot.bin exists"
  else
    say "   building the standard U-Boot ..."
    build_uboot u-boot "$P/uboot-verified.config"
  fi
  if [ -f u-boot-locked/u-boot.bin ]; then
    skip "u-boot-locked/u-boot.bin exists"
  else
    say "   building the locked U-Boot ..."
    [ -d u-boot-locked ] || run cp -a u-boot u-boot-locked
    build_uboot u-boot-locked "$P/uboot-verified.config" "$P/uboot-locked.config"
  fi
  # Unsigned legacy images must not boot (README section 9: DISTRO_DEFAULTS can turn them back on).
  for d in u-boot u-boot-locked; do
    grep -qx '# CONFIG_LEGACY_IMAGE_FORMAT is not set' $d/.config ||
      die "$d/.config allows legacy images; see README section 6.8 (check_fragments)"
  done
  say "   ok: legacy images are off in both builds"
}

step4() {   # Alpine root tree: verify, unpack as root, add init table, start-up script and image name
  step 4 "Alpine root tree (sudo)"
  cd "$WORK"
  mkdir -p dl
  local f
  for f in "$ALPINE_TAR" "$ALPINE_TAR.sha256" "$ALPINE_TAR.asc"; do
    if [ -s "dl/$f" ]; then skip "dl/$f exists"; else run curl -fL -o "dl/$f" "$ALPINE_URL/$f"; fi
  done
  [ -s dl/ncopa.asc ] || run curl -fL -o dl/ncopa.asc "$ALPINE_KEY"
  ( cd dl
    run sha256sum -c "$ALPINE_TAR.sha256"
    gpg --dearmor < ncopa.asc > ncopa.gpg
    run gpgv --keyring ./ncopa.gpg "$ALPINE_TAR.asc" "$ALPINE_TAR" )
  say "   ok: checksum and signature of $ALPINE_TAR"
  if [ -e rootfs ]; then
    skip "rootfs/ exists (delete it with sudo rm -r rootfs to unpack again)"
    return
  fi
  say "   unpacking as root; sudo may ask for your password ..."
  sudo -v || die "sudo needs your password: run this script in your own terminal"
  run sudo mkdir rootfs
  run sudo tar -xzf "dl/$ALPINE_TAR" -C rootfs
  run sudo install -m 644 "$P/rootfs-overlay/etc/inittab" rootfs/etc/inittab
  run sudo install -m 755 "$P/rootfs-overlay/etc/rc.sysinit" rootfs/etc/rc.sysinit
  echo alpine-ibd | run sudo tee rootfs/etc/hostname
  printf 'IMAGE_ID=alpine-ibd\nIMAGE_VERSION=1\n' | run sudo tee -a rootfs/usr/lib/os-release
  say "   ok: rootfs/"
}

step5() {   # disk, device trees, signing key, control device tree
  step 5 "disk, device trees and signing key"
  cd "$WORK"
  [ -x u-boot/tools/fdt_add_pubkey ] || die "u-boot/tools/fdt_add_pubkey missing: run step 3 first"
  if [ -e disk.img ]; then
    skip "disk.img exists (never replaced: it may hold installed versions)"
  else
    run "$P/make-disk.sh"
  fi
  if [ -e base.dtb ]; then
    skip "base.dtb exists"
  else
    run "$P/qemu-run.sh" dump                                       # virt.dtb
    run dtc -@ -I dts -O dtb -o tpm-log.dtbo "$P/tpm-log.dtso"
    run fdtoverlay -i virt.dtb -o base.dtb tpm-log.dtbo             # TPM event-log region
    run fdtput -d base.dtb /chosen rng-seed                         # never sign QEMU's random seed
  fi
  if [ -e keys/dev.key ]; then
    skip "keys/dev.key exists (never replaced: images signed with it would stop booting)"
  else
    mkdir -m 700 -p keys
    (umask 077; run openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out keys/dev.key)
    run openssl req -batch -new -x509 -days 3650 -key keys/dev.key -subj "/CN=alpine-ibd dev/" -out keys/dev.crt
  fi
  if [ -e control.dtb ] && [ control.dtb -nt base.dtb ] && [ control.dtb -nt keys/dev.crt ]; then
    skip "control.dtb is newer than base.dtb and the key"
  else
    run cp base.dtb control.dtb
    run u-boot/tools/fdt_add_pubkey -a sha256,rsa2048 -k keys -n dev -r conf control.dtb
  fi
  say "   ok: disk.img, base.dtb, keys/, control.dtb"
}

for s in "${STEPS[@]}"; do
  [ "$s" = 1 ] || [ -d "$WORK/logs" ] || die "$WORK does not exist: run step 1 first"
  "step$s"
done
say "== Done. Next: HOWTO.md step 6 (sudo $P/build-image.sh 1 a, in $WORK)."
