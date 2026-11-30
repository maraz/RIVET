# RIVET
RIVET: RISC-V Image-based Verified-boot Educational Testbed. 

contact: Manolis Marazakis (Institute of Computer Science, FORTH - Greece) |
email: maraz@ics.forth.gr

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

## Attack sequences and outcomes (all tested)

| # | Attacker action | Stopped by | Result |
| --- | --- | --- | --- |
| 1 | Edits a file in the root partition | dm-verity, at first read | `data block 205 is corrupted`, kernel panic |
| 2 | Flips a byte of the kernel in the boot image | Kernel hash in the signed configuration | Not booted |
| 3 | Weakens the command line in place (`ignore_corruption`) | Device-tree hash | Not booted |
| 4 | Re-signs the boot image with their own key | Required signature, key in control DTB | Not booted |
| 5 | Supplies a boot image with no signature | Required signature | Not booted |
| 6 | Types `booti` / `bootefi` at the prompt | Commands compiled out | Unknown command |
| 7 | Damages the new version's boot image | Fallback slot | Previous version boots |
| 8 | At the prompt, boots FIT components directly (`bootm addr:kernel - addr:fdt`) | — | **Bypass** on the standard U-Boot: an unsigned image boots |
| 9 | At the prompt, `setenv bootargs …; boot` | — | **Bypass** on the standard U-Boot: the genuine image boots without dm-verity and serves a tampered root. **PCR 1 records it** |
| 10 | Keys and Ctrl-C at the console, locked U-Boot | No prompt, reset loop, Ctrl-C ignored | No prompt in 30 s (86 to 92 resets); 8 and 9 unreachable |


## Component technologies used in the RIVET demonstrator 
This section introduces each technology the system is built from: what it is, and what it does
here. References follow each part. Section 11 expands the acronyms.

| Technology | Role in this system | Section |
| --- | --- | --- |
| RISC-V, SBI, OpenSBI | CPU architecture; M-mode firmware below U-Boot | [10.1](#101-risc-v-sbi-and-opensbi) |
| QEMU `virt` | Emulated board, its device tree, the TPM connection | [10.2](#102-qemu-and-the-virt-board) |
| Devicetree, FIT | Hardware description and signed command line; the signed boot image format | [10.3](#103-devicetree-and-the-fit-image-format) |
| U-Boot | Boot loader: verified boot, measured boot, A/B selection | [10.4](#104-u-boot-verified-and-measured-boot) |
| Device mapper, dm-verity, dm-init | Block-level integrity of the root, set up without an initramfs | [10.5](#105-linux-device-mapper-dm-verity-and-dm-init) |
| EROFS | Read-only root file system image | [10.6](#106-erofs) |
| TCG, TPM 2.0, swtpm, tpm2-tools | Measurement record, event log, basis for attestation and sealing | [10.7](#107-tcg-tpm-20-and-measured-boot) |
| Alpine Linux, BusyBox | User space | [10.8](#108-alpine-linux-and-busybox) |
| GPT, FAT, mtools, pexpect | Disk layout, boot partition, test harness | [10.9](#109-disk-image-and-test-tooling) |

### RISC-V, SBI and OpenSBI

**RISC-V** is an open instruction-set architecture, first developed at UC Berkeley and now maintained
by RISC-V International. Its privileged architecture defines three modes: machine mode (M) for
firmware, supervisor mode (S) for an OS kernel, and user mode (U). Only M-mode has full control of the
hardware, so S-mode software asks the firmware for services such as timers, inter-processor
interrupts, starting harts and power-off. It does so through the **Supervisor Binary Interface
(SBI)**, a calling convention based on the `ecall` instruction.

**OpenSBI** is the reference SBI implementation. QEMU loads it as the default firmware (`-bios`) of the
`virt` board. It sets up M-mode on every hart and then jumps to the `-kernel` payload in S-mode,
which here is U-Boot. Linux later uses SBI for its early console (`earlycon=sbi`) and to start the
other harts. In this design OpenSBI is trusted but not checked (section 7, L1).

References:
- RISC-V instruction-set manuals, unprivileged and privileged: <https://github.com/riscv/riscv-isa-manual>
- RISC-V SBI specification: <https://github.com/riscv-non-isa/riscv-sbi-doc>
- OpenSBI: <https://github.com/riscv-software-src/opensbi>

### QEMU and the `virt` board

**QEMU** emulates a whole machine. On an x86-64 host it runs RISC-V code with **TCG, the Tiny Code
Generator**, which translates blocks of guest instructions into host code. (This TCG has nothing to
do with the Trusted Computing Group of section 10.7.)

The **`virt` board** is a generic machine that exists only in QEMU. It has RAM from `0x80000000`, a
16550 UART, virtio-mmio devices (the disk here) and a platform bus for devices added on the command
line, such as the TPM. QEMU generates the board's device tree at start-up. `qemu-run.sh dump` saves
it (`-M virt,dumpdtb=`), and every device tree in this project starts from that copy, so any change to
the machine definition means dumping the tree again and re-signing. QEMU 10.2 also adds a random
`/chosen/rng-seed`, which has to be removed before signing (section 9).

The TPM is the `tpm-tis-device` front end, a TPM with the TIS register interface mapped into memory.
`-tpmdev emulator` connects it over a Unix socket to an `swtpm` process on the host (section 10.7).

References:
- QEMU RISC-V `virt` board: <https://www.qemu.org/docs/master/system/riscv/virt.html>
- QEMU TPM emulation: <https://www.qemu.org/docs/master/specs/tpm.html>
- QEMU Tiny Code Generator: <https://www.qemu.org/docs/master/devel/tcg.html>

### Devicetree and the FIT image format

**Devicetree** is a data structure that describes hardware the OS cannot discover by probing: CPUs,
memory, interrupt controllers and devices with their addresses. It descends from Open Firmware
(IEEE 1275). `dtc` compiles a source (`.dts`) into a flattened blob (`.dtb`). An overlay (`.dtso`
with `/plugin/`, compiled to `.dtbo`) patches a base tree, and `fdtoverlay` applies it at build time.
The `/chosen` node passes boot parameters, including the kernel command line in `bootargs`.

This project uses device trees in three roles:
- the **OS device tree** in each FIT image: QEMU's tree with `/chosen/bootargs` set to the dm-verity
  command line, so signing the tree signs the command line;
- the **U-Boot control device tree** (`control.dtb`), which holds the public key under `/signature`
  and is the trust anchor;
- the **`tpm-log.dtso` overlay**, which reserves 64 KiB of RAM for the TPM event log and points the
  TPM node at it.

**FIT (Flattened Image Tree)** is U-Boot's image format, and is itself a device tree. An image source
(`.its`) lists *images* (kernel, device tree, ramdisk …), each with its hashes, and *configurations*
that combine them. `mkimage` compiles it into an `.itb` with the data embedded. A FIT signature covers
a configuration rather than a single image: the configuration node and the hashes of the images it
lists in `sign-images`. An attacker therefore cannot pair a signed kernel with a device tree taken
from another signed image. `mkimage -k` signs; `fdt_add_pubkey -r conf` writes the public key into the
control device tree and marks it required for every configuration.

References:
- Devicetree specification: <https://www.devicetree.org/specifications/>
- dtc and libfdt, including `fdtput` and `fdtoverlay`: <https://git.kernel.org/pub/scm/utils/dtc/dtc.git>
- Linux devicetree overlay notes: <https://docs.kernel.org/devicetree/overlay-notes.html>
- Flattened Image Tree specification: <https://fitspec.osfw.foundation/>
- U-Boot FIT documentation: <https://docs.u-boot.org/en/latest/usage/fit/index.html>

### U-Boot: verified and measured boot

**U-Boot** ("Das U-Boot") is the most widely used boot loader on embedded boards. Here it is built from
`qemu-riscv64_smode_defconfig` as the S-mode payload of OpenSBI. It loads the boot images from the
FAT partition of the virtio disk and starts Linux with `bootm`. The configuration fragments in
`alpine-ibd-scripts/` add three features:
- **Verified boot** (`FIT_SIGNATURE`, `RSA`). `bootm` checks the configuration signature against the
  keys in the control device tree before it uses any image. A key marked `required = "conf"` must
  verify; without such a key, unsigned images still boot. The feature dates from 2013 (LWN article
  below).
- **Measured boot** (`MEASURED_BOOT`, `TPM_V2`, `TPM2_MMIO`). Before starting the OS, U-Boot extends
  TPM PCRs with what it loaded and writes an event log in the TCG format (section 10.7).
- **Lock-down** (`uboot-locked.config`): no prompt and fewer boot commands (section 4).

References:
- U-Boot documentation: <https://docs.u-boot.org/en/latest/>
- U-Boot on QEMU RISC-V: <https://docs.u-boot.org/en/latest/board/emulation/qemu-riscv.html>
- FIT signature verification (`doc/usage/fit/signature.rst`): <https://docs.u-boot.org/en/latest/usage/fit/signature.html>
- U-Boot verified boot overview: <https://docs.u-boot.org/en/latest/usage/fit/verified-boot.html>
- U-Boot measured boot: <https://docs.u-boot.org/en/latest/usage/measured_boot.html>
- S. Glass, "Verified U-Boot", LWN.net, 2013: <https://lwn.net/Articles/571031/>
- Source repository: <https://source.denx.de/u-boot/u-boot>

### Linux device mapper: dm-verity and dm-init

The **device mapper** is Linux's framework for virtual block devices. A *table* maps ranges of a new
device onto underlying devices through *targets* such as `linear`, `crypt` (dm-crypt), `integrity`
or `verity`. LVM and cryptsetup are built on it.

**dm-verity** is a read-only target that checks a block device against a **hash tree** (a Merkle
tree). The data device is divided into 4 KiB blocks. The salted SHA-256 hash of each block goes into
the hash device, those hashes are hashed again level by level, and the single **root hash** at the
top stands for the whole device. Checking is lazy: a block is verified when it is read from the
disk, not at mount time, so a large image costs nothing at start-up. Whoever supplies the root hash
decides what the device may contain, which is why it sits in the signed command line here. On a
mismatch the target returns an I/O error by default; this project uses `panic_on_corruption`, and
`restart_on_corruption` and `ignore_corruption` are the other choices. dm-verity was written for
ChromeOS and is also the basis of Android verified boot. `veritysetup format`, part of cryptsetup,
builds the hash tree and prints the root hash and salt.

**dm-init** creates device-mapper devices from the kernel command line (`dm-mod.create=`) before the
root file system is mounted. Without it, an initramfs would have to run `veritysetup open`. Here the
table names the data and hash partitions by GPT label and gives the number of data blocks, the root
hash and the salt. `dm-mod.waitfor=` makes the kernel wait for those partitions, and
`root=/dev/dm-0` mounts the result.

References:
- Device mapper: <https://docs.kernel.org/admin-guide/device-mapper/index.html>
- dm-verity: <https://docs.kernel.org/admin-guide/device-mapper/verity.html>
- dm-init (`dm-mod.create=`): <https://docs.kernel.org/admin-guide/device-mapper/dm-init.html>
- cryptsetup: <https://gitlab.com/cryptsetup/cryptsetup>; `veritysetup(8)`:
  <https://man7.org/linux/man-pages/man8/veritysetup.8.html>; DMVerity notes:
  <https://gitlab.com/cryptsetup/cryptsetup/-/wikis/DMVerity>
- For section 8.6: dm-crypt <https://docs.kernel.org/admin-guide/device-mapper/dm-crypt.html> and
  dm-integrity <https://docs.kernel.org/admin-guide/device-mapper/dm-integrity.html>

### EROFS

**EROFS (Enhanced Read-Only File System)** is a Linux file system for read-only images. It was
developed at Huawei for Android system partitions, entered the kernel in Linux 4.19 (staging), and
became a regular file system in Linux 5.4. Its on-disk format is compact and block-aligned. Metadata
and the tails of small files can be stored inline. Data can be stored plain or compressed (LZ4,
LZMA, DEFLATE, Zstandard) into fixed-size output blocks, which keeps random reads cheap. Besides
Android, it is used for container images (composefs, Nydus) and other image-based systems.

A read-only format suits an image-based root: there is no journal, free-space map or other
bookkeeping that would need writing, and the image is exactly what the build produced. Here
`mkfs.erofs` writes the Alpine tree uncompressed, with 4 KiB blocks, the same size as dm-verity's data
blocks. The kernel needs only `EROFS_FS`.

Rebuilding the same tree gives a different root hash, because `mkfs.erofs` uses a random file-system
UUID and `veritysetup` a random salt. Reproducible images (section 8.8) would need fixed values:
`mkfs.erofs -U <uuid> -T <timestamp>` and `veritysetup --salt <hex>`.

References:
- Kernel documentation: <https://docs.kernel.org/filesystems/erofs.html>
- Project site: <https://erofs.docs.kernel.org/>
- erofs-utils (`mkfs.erofs`, `fsck.erofs`, `dump.erofs`): <https://git.kernel.org/pub/scm/linux/kernel/git/xiang/erofs-utils.git>
- X. Gao et al., "EROFS: A Compression-friendly Readonly File System for Resource-scarce Devices",
  USENIX ATC 2019: <https://www.usenix.org/conference/atc19/presentation/gao>

### TCG, TPM 2.0 and measured boot

**The Trusted Computing Group (TCG)** is an industry standards body, founded in 2003 as the successor
of the Trusted Computing Platform Alliance. It publishes the TPM specifications and the platform
profiles around them. Three of them matter here:
- the **TPM 2.0 Library** specification: the TPM's commands, PCRs, keys, NV storage and
  authorisation policies (also published as ISO/IEC 11889);
- the **PC Client Platform Firmware Profile (PFP)**: which PCR each boot component is measured into,
  and the format of the **event log** (crypto-agile `TCG_PCR_EVENT2` records, one digest per PCR
  bank). U-Boot follows its event format and PCR roles: PCR 0 for the firmware itself, PCR 1 for
  platform configuration such as the device tree and `bootargs`, and PCR 8, which the profile leaves
  to the OS, for the kernel;
- the **PC Client Platform TPM Profile (PTP)**: the hardware interfaces, including the **TIS**
  register interface that QEMU's `tpm-tis-device` and Linux's `tpm_tis` driver implement.

Linux's TPM options (`CONFIG_TCG_TPM`, `CONFIG_TCG_TIS`) are named after the Trusted Computing Group,
not after QEMU's Tiny Code Generator of section 10.2.

**A TPM (Trusted Platform Module)** is a small security processor: a discrete chip, firmware in a
SoC's isolated execution environment or, here, software. Its **Platform Configuration Registers
(PCRs)** cannot be written, only *extended*: `PCR_new = SHA-256(PCR_old ‖ digest)`. They return to
zero only when the platform resets, so the final value is a digest of the whole sequence of
measurements, in order, and nothing that runs later can restore an earlier value. A TPM 2.0 keeps one
bank of PCRs per hash algorithm; this project uses the SHA-256 bank. The TPM can also *quote* PCR
values, signing them with a key it protects, for remote attestation. It can *seal* data so that it is
released only when the PCRs satisfy a policy (sections 8.5 and 8.6). Its NV indices and monotonic
counters can hold a rollback minimum (section 8.2).

**Verified boot and measured boot** complement each other:
- *Verified boot enforces.* Each stage checks the next against a known key and refuses to run it
  otherwise.
- *Measured boot records.* Each stage hashes the next into a PCR and appends an entry to the event
  log before running it, but runs it in any case. The record only has an effect when something
  checks it: a remote verifier that compares a quote with reference values, or the TPM refusing to
  unseal a secret.

This project uses both, and attack 9 shows why: verification was bypassed, but PCR 1 recorded the
change. The event log says *what* was measured; replaying it must reproduce the PCR values, and
`predict-pcr.py` computes the expected PCR 1 and PCR 8 from the build outputs.

**swtpm** is a software TPM emulator built on **libtpms**, a library derived from the TCG reference
implementation of TPM 2.0. `qemu-run.sh` starts a fresh `swtpm` for every boot, so the PCRs start at
zero as after a power-on, while the TPM's persistent state stays in `work/tpm/`.

**tpm2-tools** are command-line tools built on the TPM2 Software Stack (TSS) of the tpm2-software
project. `tpm2_eventlog` parses and replays the event log (section 6.4). `tpm2_quote`,
`tpm2_checkquote`, `tpm2_policypcr`, `tpm2_policyauthorize`, `tpm2_create`, `tpm2_unseal` and
`tpm2_nvdefine` are the building blocks of section 8.

In the guest, the Linux TPM driver exposes the PCRs under `/sys/class/tpm/tpm0/pcr-sha256/`. It finds
the event log through the TPM node's `memory-region` and exposes it as
`/sys/kernel/security/tpm0/binary_bios_measurements`.

References:
- Trusted Computing Group: <https://trustedcomputinggroup.org/>
- TPM 2.0 Library specification: <https://trustedcomputinggroup.org/resource/tpm-library-specification/>
- TCG PC Client Platform Firmware Profile: <https://trustedcomputinggroup.org/resource/pc-client-specific-platform-firmware-profile-specification/>
- TCG PC Client Platform TPM Profile (PTP): <https://trustedcomputinggroup.org/resource/pc-client-platform-tpm-profile-ptp-specification/>
- W. Arthur and D. Challener, *A Practical Guide to TPM 2.0*, Apress 2015 (open access):
  <https://doi.org/10.1007/978-1-4302-6584-9>
- Linux TPM documentation: <https://docs.kernel.org/security/tpm/index.html>; event log:
  <https://docs.kernel.org/security/tpm/tpm_event_log.html>
- swtpm: <https://github.com/stefanberger/swtpm>; libtpms: <https://github.com/stefanberger/libtpms>
- tpm2-tools: <https://github.com/tpm2-software/tpm2-tools> (manual pages:
  <https://tpm2-tools.readthedocs.io/en/latest/>); tpm2-software project: <https://tpm2-software.github.io/>

### Alpine Linux and BusyBox

**Alpine Linux** is a small, security-oriented distribution built on **musl** libc and **BusyBox**,
with the `apk` package manager. Its *mini root file system* is a tarball of the base system without
a kernel. Releases are published with a SHA-256 checksum and a GPG signature made with the key of
Alpine's lead developer, Natanael Copa (`ncopa.asc`); section 6.1 checks both before unpacking. A full
Alpine installation starts OpenRC. This image uses BusyBox `init` instead, with an `/etc/inittab` that
runs `/etc/rc.sysinit` once and then a login on the serial console.

**BusyBox** combines a shell and several hundred Unix utilities, `init` among them, in one binary.

References:
- Alpine Linux: <https://alpinelinux.org/>; downloads and signatures: <https://alpinelinux.org/downloads/>
- BusyBox: <https://busybox.net/>
- musl libc: <https://musl.libc.org/>

### Disk image and test tooling

- **GPT (GUID Partition Table)** is the partition format defined in the UEFI specification. Each entry
  has a name, which the kernel accepts as `PARTLABEL=`. That is how a signed command line names its
  slot without depending on device numbering.
- **FAT** holds the boot partition, which U-Boot reads natively. **mtools** (`mcopy`, `mdel`) edit
  the FAT image as an ordinary file, without mounting it and without root rights.
- **pexpect** drives the QEMU serial console from Python: `tests/console.py` waits for console
  messages and types at the prompt as a person would.

References:
- UEFI specification (GPT disk layout is chapter 5): <https://uefi.org/specifications>
- GNU mtools: <https://www.gnu.org/software/mtools/>
- pexpect: <https://pexpect.readthedocs.io/en/stable/>

### Related designs and further reading

- **Android Verified Boot (AVB 2.0)**: dm-verity for system partitions, a signed `vbmeta` structure
  with hashes and root hashes, A/B slots, and rollback indexes in tamper-evident storage. It is the
  model for section 8.2.
  <https://source.android.com/docs/security/features/verifiedboot>,
  <https://android.googlesource.com/platform/external/avb/+/main/README.md>
- **ChromeOS verified boot**, where dm-verity originated: A/B kernel partitions with try counters.
  <https://www.chromium.org/chromium-os/chromiumos-design-docs/verified-boot/>
- **UAPI Group specifications** (Discoverable Partitions, Boot Loader Specification, Unified Kernel
  Images) and L. Poettering, "Fitting Everything Together" (2022): the systemd view of image-based
  Linux with TPM-bound encryption. <https://uapi-group.org/specifications/>,
  <https://0pointer.net/blog/fitting-everything-together.html>
- **OSTree**: atomic, versioned updates of file-system trees rather than block images.
  <https://ostreedev.github.io/ostree/>
- **Keylime**: remote attestation as a service, from TPM quotes and event logs (section 8.5).
  <https://keylime.dev/>
- **libp11**: the OpenSSL engine for PKCS#11 tokens behind `mkimage -N pkcs11` (section 8.8).
  <https://github.com/OpenSC/libp11>
- **Reproducible Builds** and `SOURCE_DATE_EPOCH` (sections 8.1 and 8.8).
  <https://reproducible-builds.org/>, <https://reproducible-builds.org/docs/source-date-epoch/>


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

---

Acknowledgements:
This work has been supported by the HIGHER project (Funded by HADEA/EC, under Grant Agreement Nr 101189612).
CORDIS record: https://cordis.europa.eu/project/id/101189612
Project website: https://higher-project.eu


