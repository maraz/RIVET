#!/usr/bin/env bash
# Run HOWTO.md step 9 by hand, with bash alone: the five checks (dm-verity, verified boot with
# fallback, measured boot, the two prompt bypasses, the locked U-Boot). Needs steps 1-8.
#
# usage: ./demo-step-standalone.sh [CHECK ...]     CHECK: 1 2 3 4 5 (or 9.1 ... 9.5); default all
#
# - It first lists the checks it will run, with a line on what each does, and starts on Enter.
# - For each check it prints what to expect and what to type, runs the host commands, and boots
#   QEMU on your terminal for you to drive. Quit QEMU with Ctrl-a x whenever it stops or loops.
#   Afterwards the step 8 layout is checked and put back if needed, also after Ctrl-C or an error.
# - Self-contained: no Python and nothing from tests/. The commands are copied from HOWTO.md
#   step 9; ./demo-step.sh reads them from the document instead, and adds an unattended --auto.
# - Uses <repository>/work.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORK=$REPO/work
P=../alpine-ibd-scripts                       # as in HOWTO.md step 1, relative to work/
CHECKS=()
for a in "$@"; do
  case $a in
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    [1-5]) CHECKS+=("9.$a") ;;
    9.[1-5]) CHECKS+=("$a") ;;
    *) echo "unknown argument: $a (try --help)" >&2; exit 2 ;;
  esac
done
[ ${#CHECKS[@]} -gt 0 ] || CHECKS=(9.1 9.2 9.3 9.4 9.5)

for f in control.dtb disk.img boot.fat out/image-1.itb out/image-2.itb out/image-2.its \
         out/root-1.erofs out/root-1.verity out/root-2.erofs out/root-2.verity \
         u-boot/u-boot.bin u-boot-locked/u-boot.bin; do
  [ -e "$WORK/$f" ] || { echo "FAILED: $WORK/$f is missing: run steps 1-8 first" >&2; exit 1; }
done
cd "$WORK"

install_primary() { mcopy -o -i boot.fat "$1" ::/primary.itb && $P/part.sh write boot boot.fat; }

# -- the step 8 layout: version 2 primary in slot B, version 1 fallback in slot A ---------------
fat_file_is() {      # fat_file_is NAME FILE: ::/NAME on the disk's boot partition equals FILE
  local b=$(( $($P/part.sh start boot) * 512 ))
  cmp -s <(mtype -i "disk.img@@$b" "::/$1" 2>/dev/null) "$2"
}
partition_holds() {  # partition_holds PARTITION FILE
  local n; n=$(stat -c %s "$2")
  cmp -s <(dd if=disk.img bs=512 skip="$($P/part.sh start "$1")" count=$(( (n + 511) / 512 )) \
           status=none | head -c "$n") "$2"
}
layout_ok() {
  fat_file_is primary.itb out/image-2.itb && fat_file_is fallback.itb out/image-1.itb &&
    partition_holds root-a out/root-1.erofs && partition_holds verity-a out/root-1.verity &&
    partition_holds root-b out/root-2.erofs && partition_holds verity-b out/root-2.verity
}
put_back() {
  local s v
  for s in a:1 b:2; do
    v=${s#*:}; s=${s%:*}
    partition_holds root-$s out/root-$v.erofs || $P/part.sh write root-$s out/root-$v.erofs > /dev/null
    partition_holds verity-$s out/root-$v.verity || $P/part.sh write verity-$s out/root-$v.verity > /dev/null
  done
  mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb
  install_primary out/image-2.itb > /dev/null
}
CURRENT=
check_layout() {     # report on the layout after a check; put it back if the check did not
  if layout_ok; then
    echo "   Step 8 layout: intact"
  else
    put_back
    if layout_ok; then echo "   Step 8 layout: put back (the check did not finish its restore lines)"
    else echo "   Step 8 layout: COULD NOT BE PUT BACK; run ./image-steps.sh 8" >&2; return 1; fi
  fi
}
on_exit() {          # an error or Ctrl-C in the middle of a check
  local rc=$?
  trap - EXIT INT
  if [ -n "$CURRENT" ]; then
    [ $rc -eq 130 ] && echo $'\nStopped.' || echo "FAILED in $CURRENT (exit $rc)" >&2
    check_layout || true
  fi
  exit $rc
}
trap on_exit EXIT
trap 'exit 130' INT

# -- running a check ----------------------------------------------------------------------------
pause() { read -r -p "$1" _ || echo; }
host() {             # print the host commands, then run them as written, in one bash
  printf '   $ %s\n' "$@"
  bash -c "set -e; P=$P; $(declare -f install_primary)
$(printf '%s\n' "$@")"
}
boot() {             # boot [UBOOT] -- console lines...: show what to type, then run QEMU here
  local uboot=$1; shift 2
  printf '\n   $ %s$P/qemu-run.sh control.dtb\n' "${uboot:+UBOOT=$uboot }"
  if [ $# -gt 0 ]; then
    echo "   In QEMU's console:"
    printf '     %s\n' "$@"
  fi
  echo "   Quit QEMU with Ctrl-a x whenever it stops or loops."
  pause "   Press Enter to boot ... "
  if [ -n "$uboot" ]; then UBOOT=$uboot $P/qemu-run.sh control.dtb; else $P/qemu-run.sh control.dtb; fi || true
  echo
}
declare -A TITLE=(   # one line per check: what it shows (also its heading)
  [9.1]="A changed root file system is caught (dm-verity)"
  [9.2]="Only images signed with your key boot; the previous version takes over (verified boot)"
  [9.3]="The TPM records what booted, and the host predicts it (measured boot)"
  [9.4]="The standard U-Boot prompt bypasses verified boot in two ways; the PCRs show only one"
  [9.5]="The locked U-Boot offers no prompt"
)
declare -A DOES=(    # one line per check: what it does, for the list at the start
  [9.1]="overwrite 7 bytes of /etc/motd in slot B's root, boot: dm-verity panics on reading it"
  [9.2]="sign version 2 with another key, boot: U-Boot refuses it and boots version 1"
  [9.3]="boot, read PCRs 0, 1, 8 and 9, compare PCRs 1 and 8 with the host's prediction"
  [9.4]="replace bootargs at the prompt: no dm-verity, PCR 1 changes; then boot an unsigned
          image by its parts: no signature check, PCRs as in a normal boot"
  [9.5]="boot with the locked U-Boot, then with only the other key's image: resets forever"
)
begin() {            # begin NUM EXPECTED
  CURRENT=$1
  printf '\n== %s %s\n\n   Expected:\n' "$1" "${TITLE[$1]}"
  printf '%s\n' "$2" | sed 's/^/     /'
  echo
  layout_ok || { echo "   Setting up the step 8 layout first ..."; put_back; }
}

TAMPER=(
  "OFF=\$(grep -abo 'Welcome to Alpine!' out/root-2.erofs | head -1 | cut -d: -f1)"
  "S=\$(\$P/part.sh start root-b)"
  "printf 'Pwned!!' | dd of=disk.img bs=1 seek=\$((S*512 + OFF)) conv=notrunc status=none"
)

check_9.1() {
  begin 9.1 \
"device-mapper: verity: 254:4: data block … is corrupted as soon as /etc/motd is read,
then Kernel panic - not syncing: dm-verity device corrupted. Fallback does not help here:
it covers boot images only."
  host "${TAMPER[@]}" || return
  boot "" --
  host '$P/part.sh write root-b out/root-2.erofs' || return
}

check_9.2() {
  begin 9.2 \
"sha256,rsa2048:dev- error! and Failed to verify required signature 'key-dev' for
/primary.itb. U-Boot then verifies /fallback.itb and the login banner says
image alpine-ibd version 1."
  host 'mkdir -p evil-keys && (umask 077; openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out evil-keys/dev.key)' \
       'openssl req -batch -new -x509 -key evil-keys/dev.key -subj "/CN=someone else/" -out evil-keys/dev.crt' \
       '(cd out && mkimage -f image-2.its -k ../evil-keys -r evil.itb > /dev/null)' \
       'install_primary out/evil.itb' || return
  boot "" -- "poweroff -f"
  host 'install_primary out/image-2.itb' || return
}

check_9.3() {
  begin 9.3 \
"PCR 1 (device tree: command line and root hash) and PCR 8 (kernel) must equal the
prediction printed after QEMU. PCR 0 holds U-Boot's version string; PCR 9 is the same on
every boot. Note the PCR 1 value for 9.4."
  boot "" -- 'for i in 0 1 8 9; do echo "PCR$i $(cat /sys/class/tpm/tpm0/pcr-sha256/$i)"; done' "poweroff -f"
  host '$P/predict-pcr.py out/Image.gz out/os-2.dtb' || return
}

check_9.4() {
  begin 9.4 \
"First run: the genuine version 2 passes every signature check, but U-Boot replaces its signed
command line with yours. No dm-verity device is built, and the login shows Pwned!! to Alpine!
without an error. PCR 1 differs from 9.3, so a remote verifier would notice.
Second run: U-Boot refuses the unsigned image and, with no fallback left, stops at its prompt.
Booted by its parts, the same image starts with no signature check (no sha256,rsa2048 line),
and version 2 boots. PCR 1 and PCR 8 equal the prediction printed at the end (and 9.3):
measured boot records which kernel and device tree booted, not whether they were verified."
  host "${TAMPER[@]}" || return
  boot "" -- '(press a key at "Hit any key to stop autoboot", then at the => prompt:)' \
       "setenv bootargs console=ttyS0 earlycon=sbi ro root=/dev/vda4 rootwait" "boot" \
       "cat /sys/class/tpm/tpm0/pcr-sha256/1" "poweroff -f"
  host '$P/part.sh write root-b out/root-2.erofs' \
       "sed '/signature-1 {/,/};/d' out/image-2.its > out/unsigned-2.its" \
       '(cd out && mkimage -f unsigned-2.its unsigned-2.itb > /dev/null)' \
       'mdel -i boot.fat ::/fallback.itb && install_primary out/unsigned-2.itb' || return
  boot "" -- '(at the => prompt that follows "No bootable image found":)' \
       'load virtio 0:1 ${kernel_addr_r} /primary.itb' \
       'bootm ${kernel_addr_r}:kernel - ${kernel_addr_r}:fdt' \
       'for i in 1 8; do echo "PCR$i $(cat /sys/class/tpm/tpm0/pcr-sha256/$i)"; done' "poweroff -f"
  host 'mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb && install_primary out/image-2.itb' \
       '$P/predict-pcr.py out/Image.gz out/os-2.dtb' || return
}

check_9.5() {
  begin 9.5 \
"The first run boots straight into version 2. In the second, every attempt ends in
Failed to verify required signature 'key-dev', No bootable image found and resetting ...,
over and over. No key, not even Ctrl-C, gives a prompt, so 9.4 cannot be done."
  [ -e out/evil.itb ] || { echo "   out/evil.itb is made by 9.2; run check 2 first" >&2; return 1; }
  boot u-boot-locked/u-boot.bin -- "poweroff -f"
  host 'mdel -i boot.fat ::/fallback.itb && install_primary out/evil.itb' || return
  boot u-boot-locked/u-boot.bin -- "(press keys and Ctrl-C: no prompt; then Ctrl-a x)"
  host 'mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb && install_primary out/image-2.itb' || return
}

echo "== HOWTO.md step 9 by hand"
echo "   Partitions (root and verity types from the Discoverable Partitions Specification):"
$P/part.sh table | sed 's/^/     /'
echo
echo "   What follows, in this order (each check starts from the step 8 layout and puts it back):"
for c in "${CHECKS[@]}"; do
  printf '     %s  %s\n          %s\n' "$c" "${TITLE[$c]}" "${DOES[$c]}"
done
echo "   For each: what to expect, the host commands (run for you), then a QEMU boot for you to"
echo "   drive. Quit QEMU with Ctrl-a x whenever it stops or loops."
read -r -p $'\nPress Enter to start (Ctrl-C to stop) ... ' _ ||
  { echo; echo "No input: stopped before the first check, nothing changed." >&2; exit 1; }
SUMMARY=()
for i in "${!CHECKS[@]}"; do
  c=${CHECKS[$i]}
  if "check_$c"; then
    check_layout && SUMMARY+=("$c: done") || SUMMARY+=("$c: FAILED")
  else
    SUMMARY+=("$c: FAILED"); check_layout || true
  fi
  CURRENT=
  if [ $((i + 1)) -lt ${#CHECKS[@]} ]; then
    pause $'\nPress Enter for the next check (Ctrl-C to stop) ... '
  fi
done
line=$(printf '%s  ' "${SUMMARY[@]}")
printf '\n== %s\n' "${line%  }"
case "${SUMMARY[*]}" in *FAILED*) exit 1 ;; esac
