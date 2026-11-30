# RIVET
RIVET: RISC-V Image-based Verified-boot Educational Testbed. 

## Background and Motivation
A conventional distribution is assembled on each machine: a package manager installs and upgrades
thousands of files in place. Over time every machine becomes slightly different. The root file
system is writable, so OS files and local state are mixed, and nobody can say exactly which bytes a
given device is running. That makes integrity checking and remote attestation impractical: there
is no single known-good value to compare against.

An **image-based** distribution turns this around:

- **One artefact per version.** The OS is built once, on a build host, into a single image. Every
  device runs the same bits, identified by `IMAGE_ID` and `IMAGE_VERSION` in `os-release`.
- **Read-only, verifiable root.** Because the image never changes on the device, it can be covered by
  a hash tree. One root hash then stands for every block of the OS.
- **State is separate.** Anything that changes at run time lives elsewhere. Here `/run`, `/tmp` and
  `/var` are tmpfs, rebuilt on every boot; a real device would add a persistent data partition.
- **Atomic A/B updates.** A new version is written to the idle slot while the running one stays
  untouched. The switch is a single step, and a version that fails to verify falls back to the
  previous one.
- **Predictable measurements.** The kernel, device tree and root hash are build outputs, so the TPM
  values they produce can be computed on the build host before the device ever boots. That makes
  remote attestation possible.

ChromeOS and Android use this pattern (dm-verity plus A/B slots), as do the ostree-based and
systemd "image-based Linux" designs. This demonstrator shows the smallest embedded-style version:
U-Boot verified boot, a signed FIT image and dm-verity, with **no initramfs and no service
manager**. The userland is the stock Alpine mini root file system with BusyBox init and one
start-up script.

## Threat model

**Assets.**
- The integrity of the code that runs: the kernel and the entire root file system.
- The integrity of the security configuration: the kernel command line, which carries the
  dm-verity table.
- The ability to prove afterwards which image ran (attestation).

**Attackers considered.**
1. **Offline access to the disk** (primary): a stolen or "evil-maid" device, or a compromised update
   channel. The attacker can read and change any byte of `disk.img`: boot images, root and verity
   partitions, the partition table. They can supply their own correctly built images, signed with
   their own key or not signed at all.
2. **Console access to the boot loader**: someone at the serial console who can type at the U-Boot
   prompt.

**Trusted, not checked** (the root of trust):
- OpenSBI and the U-Boot binary;
- the control device tree with the public key;
- the QEMU command line, which stands in for boot ROM, fuses and protected flash on real hardware;
- the signing key, which must stay secret;
- the build host.

**Out of scope.** Attacks on a running kernel, hardware and fault attacks, denial of service,
confidentiality (nothing is encrypted), rollback to older signed images (see limits), and
persistent state (there is none).


## Boot chain and chain of trust

```
 QEMU -dtb control.dtb        trust anchor: whoever controls the QEMU command line
   │  (public key "dev", required for every configuration)
   ▼
 OpenSBI 1.8 (M-mode)         trusted, not checked
   ▼
 U-Boot v2026.10 (S-mode)     trusted, not checked; verifies and measures what it boots
   │  loads /primary.itb, else /fallback.itb, from the FAT boot partition
   ▼
 signed FIT image             RSA-2048 signature over the configuration, which lists the
   ├─ kernel  (Image.gz)      sha256 of the kernel ...
   └─ fdt     (os-N.dtb)      ... and of the device tree, whose /chosen/bootargs holds the
                              dm-verity table: partition labels, root hash, salt, panic_on_corruption
   ▼
 Linux 6.18 (no initramfs)    dm-init builds /dev/dm-0 from the command line (dm-mod.create=)
   ▼
 dm-verity → EROFS root       every 4 KiB block checked against the hash tree on first read
   ▼
 BusyBox init → rc.sysinit    read-only root; /run, /tmp, /var on tmpfs; root login on ttyS0
```

One signature therefore pins the whole OS:

```
key in control.dtb → signature over the FIT configuration → hashes of the kernel and the device tree
→ command line in that device tree → dm-verity root hash → every block of the root file system
```

## Limitations
- **L1. The first links are trusted, not checked.** Nothing verifies or measures OpenSBI, U-Boot or the
  control device tree. PCR 0 only holds U-Boot's self-reported version string, including its build
  time. The trust anchor is effectively whoever controls the QEMU command line.
- **L2. No rollback protection.** Any image ever signed boots, including old vulnerable ones. The
  fallback depends on that.
- **L3. Fallback covers the boot image only.** A corrupted root partition under a valid boot image
  panics on every boot. So does a new version that verifies but fails in user space.
- **L4. The standard U-Boot prompt defeats verified boot** (attacks 8 and 9). The locked build closes
  this, but still contains `dhcp`/`tftp` (the board's default environment needs them), which can load
  files but not boot them.
- **L5. Measured boot records, but nobody checks.** There is no attestation and no sealing, so a
  wrong PCR 1 (attack 9) has no consequence.
- **L6. No persistent state.** All state is tmpfs and lost at power-off.
- **L7. No network, no over-the-air update.** Updates are written from the host with `dd`.
- **L8. The signing key is a file** (`work/keys/dev.key`), the same key for development and
  "production".


