Alpine image-based demonstrator on RISC-V QEMU: scripts and configuration

These are the files shown in the walk-through, as they were run.

  kernel-min.config        Step 1: kernel fragment (merge onto tinyconfig, Linux v6.12)
  uboot-verified.config    Step 2: U-Boot fragment (merge onto qemu-riscv64_smode_defconfig, v2026.10)
  rootfs-overlay/etc/      Step 3: inittab and rc.sysinit to copy into the Alpine root tree
  make-disk.sh             Step 3: create disk.img (GPT, boot + two root/verity slots) and boot.fat
  part.sh                  Step 3: write a file into a named partition of disk.img
  qemu-run.sh              Step 4: machine definition; "dump" writes virt.dtb, otherwise boots
  tpm-log.dtso             Step 4: overlay reserving memory for the TPM event log
  build-image.sh           Step 4: build EROFS + verity + signed FIT for a version and slot
  predict-pcr.py           Measured boot: predict PCR 1 and PCR 8 from the image files
  uboot-locked.config      Lock-down: merge after uboot-verified.config for a U-Boot with no
                           prompt (BOOTDELAY=-2, reset, Ctrl-C ignored, extra boot commands
                           removed); run it with UBOOT=<build>/u-boot.bin ./qemu-run.sh ...

The scripts are run from the build directory (../work in this repository).

Copy everything into your working directory, next to the linux/ and u-boot/ source trees, and follow the document.

build-image.sh must run as root because it reads root-owned files in rootfs/.
