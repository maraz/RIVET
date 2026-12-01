#!/bin/sh -e
# usage: ./build-image.sh <version> <slot: a|b>
# Produces out/root-<version>.erofs, out/root-<version>.verity and the signed
# boot image out/image-<version>.itb, whose command line pins the verity root hash.
usage() { echo "usage: $0 <version> <slot: a|b>" >&2; exit 2; }
# Both arguments end up in a sed script, in file names, in the .its source and
# (the slot) in the signed kernel command line, so accept only what all of them
# take literally: the slot is a or b; the version uses the characters os-release
# allows for IMAGE_VERSION (0-9 a-z . _ -), starts with a letter or digit and is
# at most 32 long. LC_ALL=C makes the ranges below mean ASCII only.
export LC_ALL=C
[ $# -eq 2 ] || usage
V=$1; S=$2
case $S in a|b) ;; *) usage ;; esac
case $V in ''|[!0-9a-z]*|*[!0-9a-z._-]*) usage ;; esac
[ ${#V} -le 32 ] || usage
mkdir -p out
# Alpine's etc/os-release is a symlink to ../usr/lib/os-release. Edit the real
# file: sed -i on the link would replace it with a copy that then diverges.
sed -i "s/^IMAGE_VERSION=.*/IMAGE_VERSION=$V/" rootfs/usr/lib/os-release

# 1. Read-only root image and its hash tree
rm -f out/root-$V.erofs out/root-$V.verity
mkfs.erofs --quiet out/root-$V.erofs rootfs
veritysetup format out/root-$V.erofs out/root-$V.verity > out/verity-$V.txt
chmod a+r out/root-$V.verity
ROOTHASH=$(awk '/^Root hash:/ {print $3}' out/verity-$V.txt)
SALT=$(awk '/^Salt:/ {print $2}' out/verity-$V.txt)
BLOCKS=$(awk '/^Data blocks:/ {print $3}' out/verity-$V.txt)

# 2. Device tree for the OS: QEMU's tree plus a command line that describes
#    the dm-verity device. The kernel builds the device itself (dm-init).
cp base.dtb out/os-$V.dtb
fdtput -t s out/os-$V.dtb /chosen bootargs "console=ttyS0 earlycon=sbi ro root=/dev/dm-0 rootwait dm-mod.waitfor=PARTLABEL=root-$S,PARTLABEL=verity-$S dm-mod.create=\"vroot,,,ro,0 $((BLOCKS * 8)) verity 1 PARTLABEL=root-$S PARTLABEL=verity-$S 4096 4096 $BLOCKS 1 sha256 $ROOTHASH $SALT 1 panic_on_corruption\""

# 3. Signed FIT: kernel and device tree, one configuration, one signature
gzip -9 -n -c linux/arch/riscv/boot/Image > out/Image.gz
cat > out/image-$V.its <<ITS
/dts-v1/;
/ {
	description = "alpine-ibd version $V, slot $S";
	#address-cells = <1>;
	images {
		kernel {
			description = "Linux";
			data = /incbin/("Image.gz");
			type = "kernel";
			arch = "riscv";
			os = "linux";
			compression = "gzip";
			load = <0x80200000>;
			entry = <0x80200000>;
			hash-1 { algo = "sha256"; };
		};
		fdt {
			description = "QEMU virt device tree with verity command line";
			data = /incbin/("os-$V.dtb");
			type = "flat_dt";
			arch = "riscv";
			compression = "none";
			hash-1 { algo = "sha256"; };
		};
	};
	configurations {
		default = "conf";
		conf {
			description = "alpine-ibd $V";
			kernel = "kernel";
			fdt = "fdt";
			signature-1 {
				algo = "sha256,rsa2048";
				key-name-hint = "dev";
				sign-images = "kernel", "fdt";
			};
		};
	};
};
ITS
mkimage -f out/image-$V.its -k keys -r out/image-$V.itb > out/mkimage-$V.log
# Run under sudo, everything above is root-owned; hand out/ back to the
# invoking user so the later steps and demonstrations can write there.
[ -z "$SUDO_UID" ] || chown -R "$SUDO_UID:$SUDO_GID" out
echo "version $V slot $S roothash $ROOTHASH"
