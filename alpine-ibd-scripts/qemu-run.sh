#!/bin/sh
# usage: ./qemu-run.sh dump                  write QEMU's device tree to virt.dtb
#        ./qemu-run.sh <control.dtb> [args]  boot U-Boot with that control device tree
#        UBOOT=<u-boot.bin> ./qemu-run.sh …  boot another U-Boot build (default u-boot/u-boot.bin)
# The machine definition lives only here. If you change it, dump the device
# tree again and rebuild and re-sign everything derived from it.
MACHINE="-smp 4 -m 1G -nographic
  -drive file=disk.img,format=raw,if=none,id=hd0 -device virtio-blk-device,drive=hd0
  -chardev socket,id=chrtpm,path=tpm/swtpm-sock
  -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis-device,tpmdev=tpm0"

# swtpm exits when QEMU shuts the TPM down, so start a fresh instance for every run.
# TPM state persists in tpm/; PCRs reset at each start, as on real hardware.
# An instance can outlive its QEMU (dump mode, or QEMU killed), so stop any
# leftover one first; otherwise it keeps the socket and the state directory.
# Check the arguments first: a failure after swtpm starts would leave it running.
[ $# -ge 1 ] || { echo "usage: $0 dump | $0 <control.dtb> [qemu-args...]" >&2; exit 2; }
# swtpm splits its options at commas, so the state directory's path cannot contain one.
case $PWD in *,*) echo "$0: swtpm cannot use a path with a comma: $PWD" >&2; exit 2 ;; esac
mkdir -p tpm
swtpm_ioctl --unix tpm/swtpm-sock -s 2>/dev/null
swtpm socket --tpm2 --tpmstate "dir=$PWD/tpm" \
  --ctrl "type=unixio,path=$PWD/tpm/swtpm-sock" --daemon ||
  { echo "$0: swtpm did not start" >&2; exit 1; }

if [ "$1" = dump ]; then
  # QEMU exits right after dumping, without shutting the TPM down: stop swtpm here.
  qemu-system-riscv64 -M virt,dumpdtb=virt.dtb $MACHINE
  rc=$?
  swtpm_ioctl --unix tpm/swtpm-sock -s
  exit $rc
fi
DTB=$1; shift
# UBOOT selects another U-Boot build (e.g. UBOOT=u-boot-locked/u-boot.bin).
exec qemu-system-riscv64 -M virt $MACHINE -kernel "${UBOOT:-u-boot/u-boot.bin}" -dtb "$DTB" "$@"
