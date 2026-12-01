# How to build and run RIVET from an empty directory

- **Host:** Ubuntu 26.04, x86-64, a user with `sudo`, install `qemu-system-riscv`. 
  Note: On Ubuntu 24.04, install `qemu-system-misc` instead of `qemu-system-riscv`.
- **Space and time:** about 4 GB of disk. The kernel build takes a few minutes and U-Boot under a
  minute; the test suite takes under 2.5 minutes.
- **Shell:** run everything in **one bash shell**, because later steps use the `P` variable and
  the `install_primary` function from step 1. On Ubuntu `/bin/sh` is dash, so use bash.
- **Root:** `sudo` is needed only in steps 0, 4, 6 and 8.

## 0. Installation of tools

```bash
sudo apt-get install -y qemu-system-riscv u-boot-tools device-tree-compiler gcc-riscv64-linux-gnu \
  make bison flex bc libssl-dev libgnutls28-dev swig python3-dev python3-setuptools swtpm swtpm-tools \
  tpm2-tools cryptsetup-bin erofs-utils mtools dosfstools fdisk git openssl perl \
  curl gnupg
```

## 1. Fetch this repository and set up the build directory

```bash
git clone https://github.com/maraz/RIVET.git rivet
cd rivet && mkdir work && cd work                  # all later commands run in rivet/work
P=../alpine-ibd-scripts
install_primary() { mcopy -o -i boot.fat "$1" ::/primary.itb && $P/part.sh write boot boot.fat; }
```

## 2. Fetch and build the kernel (Linux 6.18)

```bash
git clone --depth 1 -b v6.18.65 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git
(cd linux && make ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- tinyconfig &&
  scripts/kconfig/merge_config.sh -m .config ../$P/kernel-min.config &&
  make ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- olddefconfig &&
  make ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- -j$(nproc) Image)
```

## 3. Fetch and build U-Boot (v2026.10): standard and locked

```bash
git clone --depth 1 -b v2026.10 https://github.com/u-boot/u-boot
(cd u-boot && make qemu-riscv64_smode_defconfig &&
  scripts/kconfig/merge_config.sh -m .config ../$P/uboot-verified.config &&
  make CROSS_COMPILE=riscv64-linux-gnu- olddefconfig && make CROSS_COMPILE=riscv64-linux-gnu- -j$(nproc))
cp -a u-boot u-boot-locked && (cd u-boot-locked && make qemu-riscv64_smode_defconfig &&
  scripts/kconfig/merge_config.sh -m .config ../$P/uboot-verified.config ../$P/uboot-locked.config &&
  make CROSS_COMPILE=riscv64-linux-gnu- olddefconfig && make CROSS_COMPILE=riscv64-linux-gnu- -j$(nproc))
grep -x '# CONFIG_LEGACY_IMAGE_FORMAT is not set' u-boot/.config u-boot-locked/.config   # two lines
```

The last line must print two lines. If it does not, unsigned legacy images would boot (!). 

## 4. Fetch the Alpine root tree, check it, unpack it (sudo)

```bash
B=https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/riscv64; T=alpine-minirootfs-3.24.4-riscv64.tar.gz
mkdir -p dl && (cd dl && for f in $T $T.sha256 $T.asc; do curl -fLO $B/$f; done &&
  curl -fLo ncopa.asc https://alpinelinux.org/keys/ncopa.asc && sha256sum -c $T.sha256 &&
  gpg --dearmor < ncopa.asc > ncopa.gpg && gpgv --keyring ./ncopa.gpg $T.asc $T)
sudo mkdir rootfs && sudo tar -xzf dl/$T -C rootfs
sudo install -m 644 $P/rootfs-overlay/etc/inittab rootfs/etc/inittab
sudo install -m 755 $P/rootfs-overlay/etc/rc.sysinit rootfs/etc/rc.sysinit
echo alpine-ibd | sudo tee rootfs/etc/hostname
printf 'IMAGE_ID=alpine-ibd\nIMAGE_VERSION=1\n' | sudo tee -a rootfs/usr/lib/os-release
```

`sha256sum -c` must report `OK` and `gpgv` must report a good signature before you go on.

## 5. Create the disk image, device trees and signing key

```bash
$P/make-disk.sh                                    # disk.img (GPT, 5 partitions) and boot.fat
$P/qemu-run.sh dump                                # virt.dtb: QEMU's own device tree
dtc -@ -I dts -O dtb -o tpm-log.dtbo $P/tpm-log.dtso 2>/dev/null
fdtoverlay -i virt.dtb -o base.dtb tpm-log.dtbo    # add the TPM event-log region
fdtput -d base.dtb /chosen rng-seed                # never sign QEMU's random seed
mkdir -m 700 keys
(umask 077; openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out keys/dev.key)
openssl req -batch -new -x509 -days 3650 -key keys/dev.key -subj "/CN=alpine-ibd dev/" -out keys/dev.crt
cp base.dtb control.dtb && u-boot/tools/fdt_add_pubkey -a sha256,rsa2048 -k keys -n dev -r conf control.dtb
```

`control.dtb` now holds the public key, and U-Boot accepts only images signed with `keys/dev.key`.

## 6. Build version 1 and install it in slot A (sudo)

```bash
sudo $P/build-image.sh 1 a                         # out/root-1.erofs, .verity, image-1.itb
install_primary out/image-1.itb
$P/part.sh write root-a out/root-1.erofs
$P/part.sh write verity-a out/root-1.verity
```

## 7. Boot 

```bash
$P/qemu-run.sh control.dtb
```

You are logged in as root automatically. Some things to try:

```bash
grep IMAGE /etc/os-release      # IMAGE_ID=alpine-ibd, IMAGE_VERSION=1
mount | head -1                 # /dev/root on / type erofs (ro,...)
touch /usr/x                    # Read-only file system
poweroff -f                     # or quit QEMU with Ctrl-a x
```

## 8. Build version 2, install it in slot B, keep version 1 as fallback (sudo)

```bash
echo "This is image version 2." | sudo tee -a rootfs/etc/motd
sudo $P/build-image.sh 2 b
$P/part.sh write root-b out/root-2.erofs
$P/part.sh write verity-b out/root-2.verity
mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb
install_primary out/image-2.itb
$P/qemu-run.sh control.dtb                         # boots version 2; motd ends with the new line
```

## 9. See the main features work, by hand

Five checks, each starting from the step 8 layout and putting it back at the end. Lines starting
with `#   ` are typed into QEMU's console, not the host shell. Quit QEMU with Ctrl-a x whenever it
stops or loops. 

### 9.1 A changed root file system is caught (dm-verity)

```bash
OFF=$(grep -abo 'Welcome to Alpine!' out/root-2.erofs | head -1 | cut -d: -f1)
S=$($P/part.sh start root-b)
printf 'Pwned!!' | dd of=disk.img bs=1 seek=$((S*512 + OFF)) conv=notrunc status=none
$P/qemu-run.sh control.dtb                         # the signed image boots, then the kernel panics
$P/part.sh write root-b out/root-2.erofs           # repair slot B
```

Expect `device-mapper: verity: 254:4: data block … is corrupted` as soon as `/etc/motd` is read,
then `Kernel panic - not syncing: dm-verity device corrupted`. Fallback does not help here: it covers
boot images only.

### 9.2 Only images signed with your key boot; the previous version takes over (verified boot)

```bash
mkdir -p evil-keys && (umask 077; openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out evil-keys/dev.key)
openssl req -batch -new -x509 -key evil-keys/dev.key -subj "/CN=someone else/" -out evil-keys/dev.crt
(cd out && mkimage -f image-2.its -k ../evil-keys -r evil.itb > /dev/null)   # version 2, another key
install_primary out/evil.itb
$P/qemu-run.sh control.dtb                         # primary refused, fallback boots
install_primary out/image-2.itb                    # restore
```

Expect `sha256,rsa2048:dev- error!` and `Failed to verify required signature 'key-dev'` for
`/primary.itb`. U-Boot then verifies `/fallback.itb` and the login banner says
`image alpine-ibd version 1`.

### 9.3 The TPM records what booted, and the host predicts it (measured boot)

```bash
$P/qemu-run.sh control.dtb
#   for i in 0 1 8 9; do echo "PCR$i $(cat /sys/class/tpm/tpm0/pcr-sha256/$i)"; done
#   poweroff -f
$P/predict-pcr.py out/Image.gz out/os-2.dtb        # computed on the host from the build outputs
```

PCR 1 (device tree: command line and root hash) and PCR 8 (kernel) must equal the prediction. PCR 0
holds U-Boot's version string; PCR 9 is the same on every boot. Note the PCR 1 value for 9.4.

### 9.4 The standard U-Boot prompt bypasses verified boot in two ways; the PCRs show only one

```bash
OFF=$(grep -abo 'Welcome to Alpine!' out/root-2.erofs | head -1 | cut -d: -f1)
S=$($P/part.sh start root-b)
printf 'Pwned!!' | dd of=disk.img bs=1 seek=$((S*512 + OFF)) conv=notrunc status=none   # as in 9.1
$P/qemu-run.sh control.dtb                         # 1: replace the signed command line
#   (press a key at "Hit any key to stop autoboot", then at the => prompt:)
#   setenv bootargs console=ttyS0 earlycon=sbi ro root=/dev/vda4 rootwait
#   boot
#   cat /sys/class/tpm/tpm0/pcr-sha256/1
#   poweroff -f
$P/part.sh write root-b out/root-2.erofs           # repair slot B
sed '/signature-1 {/,/};/d' out/image-2.its > out/unsigned-2.its   # version 2, signature removed
(cd out && mkimage -f unsigned-2.its unsigned-2.itb > /dev/null)
mdel -i boot.fat ::/fallback.itb && install_primary out/unsigned-2.itb   # nothing valid left
$P/qemu-run.sh control.dtb                         # 2: refused, then booted by its parts
#   (at the => prompt that follows "No bootable image found":)
#   load virtio 0:1 ${kernel_addr_r} /primary.itb
#   bootm ${kernel_addr_r}:kernel - ${kernel_addr_r}:fdt
#   for i in 1 8; do echo "PCR$i $(cat /sys/class/tpm/tpm0/pcr-sha256/$i)"; done
#   poweroff -f
mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb && install_primary out/image-2.itb   # restore
$P/predict-pcr.py out/Image.gz out/os-2.dtb        # what a normal version 2 boot measures
```

In the first run, the genuine version 2 passes every signature check, but U-Boot replaces its
signed command line with yours. No dm-verity device is built, and the login shows
`Pwned!! to Alpine!` without an error. PCR 1 differs from 9.3, so a remote verifier would notice.

In the second run, U-Boot refuses the unsigned image and, with no fallback left, stops at its
prompt. Booted by its parts, the same image starts with no signature check: no `sha256,rsa2048`
line appears, only the kernel and device-tree hashes are checked, and version 2 boots. PCR 1 and
PCR 8 equal the prediction printed at the end (and 9.3): measured boot records which kernel and
device tree booted, not whether they were verified, so this boot looks normal. A changed kernel or
device tree would change PCR 8 or PCR 1.

### 9.5 The locked U-Boot offers no prompt

```bash
UBOOT=u-boot-locked/u-boot.bin $P/qemu-run.sh control.dtb   # no countdown; version 2 boots
#   poweroff -f
mdel -i boot.fat ::/fallback.itb && install_primary out/evil.itb   # nothing valid left (evil.itb: 9.2)
UBOOT=u-boot-locked/u-boot.bin $P/qemu-run.sh control.dtb   # press keys and Ctrl-C; then Ctrl-a x
mcopy -o -i boot.fat out/image-1.itb ::/fallback.itb && install_primary out/image-2.itb   # restore
```

The first run boots straight into version 2. In the second, every attempt ends in
`Failed to verify required signature 'key-dev'`, `No bootable image found` and `resetting ...`,
over and over. No key, not even Ctrl-C, gives a prompt, so 9.4 cannot be done.

## Some next steps to try

Try other attacks by hand (e.g. flipped kernel byte, weakened command line, unsigned image, `bootm` of FIT parts) 
Replay the TPM event log 
Check images and slots on the host, change U-Boot release 
Double-check what is and is not protected 
...

