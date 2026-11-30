# Addressing the limitations of the RIVET demonstrator

The limitations interact, so the order of work matters:
- rollback protection (L2) must not break fallback (L3);
- sealing secrets to PCR values (L5) must survive updates, which change PCR 1 by design;
- boot counting (L3) needs storage that survives a reset, which the current design does not have
  (the U-Boot environment is stored nowhere).

The approaches below use features present in the components already in use, unless marked
otherwise. None of them has been built or tested here yet. Each one ends with the test step that
would prove it, in the style of `tests/run_all.py`.

## Extend the chain of trust below U-Boot (L1)

- **Anchor trust in hardware.** On a real board the root of trust is a boot ROM that checks the first
  boot stage against a key hash burnt into OTP memory or eFuses. Most application SoCs offer this,
  configured per vendor. QEMU `virt` has no such ROM, so the QEMU command line stays the anchor
  there.
- **Make the first stage small, and have it check the rest.**
  - U-Boot SPL with `SPL_FIT_SIGNATURE` can load a signed `u-boot.itb` holding OpenSBI, U-Boot proper
    and U-Boot's control device tree. The public key used for the OS images then becomes part of a
    signed image instead of a trusted file.
  - On QEMU this is `qemu-riscv64_spl_defconfig`: SPL runs in M-mode from `-bios`, and OpenSBI is
    packed into `u-boot.itb`. The trusted part shrinks from OpenSBI, U-Boot and the device tree to
    the SPL binary and the key inside it.
- **Measure what runs, before it runs.** Each stage should extend the hash of the next into PCR 0
  (the CRTM role). U-Boot measures only what `bootm` starts; `SPL_TPM` exists, but SPL has no measured
  boot, so this needs new code. Without it, PCR 0 attests only to a version string.
- **Make PCR 0 predictable.** PCR 0 includes U-Boot's build time. Building U-Boot with a fixed
  `SOURCE_DATE_EPOCH` (which U-Boot honours) gives a stable value that can be published with each
  release.
- *Test:* change one byte of U-Boot proper inside `u-boot.itb`; SPL must refuse to start it.

## Rollback protection (L2)

The usual design, as in Android verified boot, has three parts:
- a **version number inside the signed part of the image**;
- a **minimum version** kept in storage that can only move forward;
- a rule that the minimum is **raised only after the new version has proved itself**.

- **Where the version lives.** It must be inside what the signature covers: a property of the signed
  FIT configuration, or `IMAGE_VERSION` on the signed command line.
- **Where the minimum lives.** A TPM NV index, either an NV counter that can only increase or an index
  writable only with an authorisation the OS never sees, or OTP memory on hardware.
- **Who enforces it.** There are two options:
  - *In U-Boot, after signature verification.* This is the stronger option, since an old kernel never
    starts. It needs a small U-Boot patch. v2026.10 has `tpm2_nv_read_value()` and
    `tpm2_nv_write_value()` in its TPM library, but the `tpm2` command offers no NV subcommands, and
    FIT verification has no rollback check. (The VBE "abrec" boot method says it "will eventually
    provide rollback protection".)
  - *In the OS, in `rc.sysinit`.* The script compares `IMAGE_VERSION` with the NV index and powers
    off if it is lower. An old image cannot skip its own check, because dm-verity protects it. It is
    weaker, though: the old kernel has already run, and `tpm2-tools` must be in the image.
- **Keeping fallback working.**
  - Raise the minimum only in the commit step of section 8.3, once the new version has booted
    successfully.
  - During the trial boot the old version stays allowed, so fallback still works. After the commit,
    copy the new version into the fallback slot.
- **Complements.** Retiring a signing key (section 8.8) blocks everything signed with it at once.
  Attestation policy (section 8.5) can detect retired versions by their PCR values even where nothing
  enforces it.
- *Test:* set the minimum to 2 and install version 1 as primary with no fallback. U-Boot must refuse
  it while version 2 still boots.

## 8.3 Recover from a bad root file system: trial boot and boot counting (L3)

- **Count boot attempts in U-Boot.**
  - With `BOOTCOUNT_LIMIT`, U-Boot increments a counter on every boot. Once it exceeds `bootlimit`,
    U-Boot runs `altbootcmd` instead of `bootcmd`, for example booting `fallback.itb` and marking the
    new version bad.
  - The counter must survive a reset. The environment is stored nowhere here, but `BOOTCOUNT_FS` keeps
    the counter in a file on a file system, such as the FAT boot partition (it needs FAT write
    support). The alternatives are a TPM NV index or, on QEMU, a pflash device.
- **Turn hangs into resets.** Today a dm-verity error panics and the machine stops. Add `panic=5` to
  the signed command line so a panic reboots, or use dm-verity's `restart_on_corruption`. Each failure
  then becomes another counted attempt.
- **Confirm success from user space.**
  - At the end of `rc.sysinit`, or after a health check, reset the counter and make the trial version
    permanent. This is also the commit step of section 8.2.
  - A version that boots but cannot reach that point is abandoned automatically after `bootlimit`
    attempts.
- *Test:* corrupt root-b under a valid version 2. After `bootlimit` panics and resets, version 1 must
  boot without any help.

## 8.4 Keep the boot loader closed (L4)

- **Ship only the locked build.** Keep the standard build for development, signed with a different
  key (section 8.8), so a development U-Boot cannot boot production images.
- **Make the command line unchangeable, even with a prompt.**
  - U-Boot's environment access flags can mark a variable read-only, through `.flags` in the default
    environment or `CFG_ENV_FLAGS_LIST_STATIC` in the board header. For example `bootargs:sr` makes
    `bootargs` a read-only string, so `setenv bootargs` fails.
  - This adds defence in depth against attack 9 and has not been tested here.
- **Remove the network loaders as well.** The board's default environment (`qemu-riscv.h`) lists a
  DHCP boot target, which is why `CMD_NET` and `CMD_DHCP` had to stay. Redefine `BOOT_TARGET_DEVICES`,
  or supply a custom default environment, and they can go.
- **Keep measured boot as the backstop.** Attack 9 showed that PCR 1 records exactly what was changed.
  Section 8.5 turns that record into a consequence.
- *Test:* on a U-Boot that still has a prompt but sets `bootargs:sr`, `setenv bootargs …` must be
  refused.

## 8.5 From measurement to enforcement: attestation and sealing (L5)

- **Remote attestation.**
  1. The device creates an attestation key in its TPM; on hardware it is certified via the TPM's
     endorsement key (EK).
  2. A verifier sends a fresh nonce. The device answers with a TPM quote (`TPM2_Quote`, signed by that
     key) over PCRs 0, 1 and 8, plus the event log.
  3. The verifier checks the signature, replays the log as in Phase 7, and compares the result with
     reference values published by the build. `predict-pcr.py` already computes them for PCR 1 and 8.

  `tpm2_quote` and `tpm2_checkquote` demonstrate this end to end; frameworks such as Keylime run it
  as a service. A device showing the PCR 1 of attack 9 fails attestation.
- **Local enforcement by sealing.**
  - Seal a secret, such as the data-partition key of section 8.6, to a TPM policy over PCR 1 and 8.
    Only the expected kernel, command line and root hash can unseal it.
  - Because every release changes PCR 1, a fixed PCR policy would break on update. Use an *authorised*
    policy instead (`TPM2_PolicyAuthorize`): the release process signs each new set of expected PCR
    values, and the TPM accepts any set signed by the release key.
  - Adding an NV condition (`TPM2_PolicyNV`) against the minimum version of section 8.2 also locks
    old versions out of the secret.
- **Mind PCR 0.** Until U-Boot is built reproducibly (section 8.1), leave PCR 0 out of policies, or
  pin it per U-Boot release.
- *Test:* unsealing works on version 1 and version 2, and fails after the `bootargs` bypass of attack 9.

## 8.6 Persistent state, done safely (L6)

- **Add a data partition.**
  - It needs a new GPT entry and a mount in `rc.sysinit`, for example `/var`. The device tree and the
    signed images do not change.
  - `/etc` stays in the image; `OVERLAY_FS` is already in the kernel if a writable `/etc` layer is
    ever needed.
- **Encrypt it, and bind it to the verified OS.** Format it with LUKS2 (dm-crypt) and keep the key
  sealed in the TPM as in section 8.5. A stolen disk then reveals nothing, and an image that does not
  measure correctly cannot read the state. dm-integrity, or LUKS2 with authenticated encryption, also
  detects tampering with the stored data.
- **Factory reset** becomes: discard the sealed key and reformat the partition.
- **Packages needed.** `cryptsetup` and `tpm2-tools` must be in the image. That needs the walk-through's
  optional `apk` step (riscv64 binaries under `qemu-user-static`), or a root tree built with a cross
  toolchain.
- *Test:* data written in one boot is present in the next, and unreadable after the attack-9 bypass.

## 8.7 Network and over-the-air updates (L7)

- **Add a network device** (`virtio-net`). This changes QEMU's device tree, so dump it again and
  re-sign every image and `control.dtb`, as `qemu-run.sh` warns.
- **Write an update agent for the guest** that does what Phase 8 did from the host:
  1. Download the root image, the hash tree and the signed FIT for the idle slot.
  2. Write the two slot partitions, then set the new `primary.itb` with the old one as `fallback.itb`.
  3. Reboot into a trial boot (section 8.3) and commit after the health check, which also raises the
     rollback minimum (section 8.2).

  There is no need to verify the signature on the device before writing: U-Boot will refuse a bad
  image. The agent should check the download's integrity, though, to avoid wasting a trial boot.
- **The agent needs raw access** to the slot partitions and write access to the boot partition. In the
  design above that is the only writable path into the OS, so keep it small.
- *Test:* run the update from inside the guest, then repeat the update and fallback checks of Phase 8.

## 8.8 Protect the signing key (L8)

- **Move the key into an HSM or a smart card.** `mkimage` signs through OpenSSL engines:
  `mkimage -N pkcs11 -k "pkcs11:…"` uses the PKCS#11 engine (libp11), as documented in U-Boot's
  `doc/usage/fit/signature.rst`. The private key then never exists as a file.
- **Separate keys by purpose.** Use a development key on development devices only and a production key
  kept offline. Production U-Boot builds contain only the production public key.
- **Plan for key rollover.**
  - `control.dtb` can hold several public keys, and `required-mode` (`fdtput -t s control.dtb
    /signature required-mode any`) selects whether *any* or *all* required keys must verify.
  - `any` allows signing with an old or new key during a rollover. `all` enforces two signatures, for
    example from two people.
  - Retiring a key means shipping a control device tree without it. With section 8.1 that is a signed
    update of `u-boot.itb`.
- **Make builds reproducible.** With reproducible builds anyone can rebuild a release and check that
  the signed image matches the published source.
- *Test:* an image signed with a retired key is refused, and one signed through the HSM boots.


# Acronyms and terms used

| Term | Meaning |
| --- | --- |
| A/B | Update scheme with two copies (slots) of the OS: one runs while the other is updated |
| CRTM | Core Root of Trust for Measurement: the first code that measures, and is trusted to report itself |
| DHCP | Dynamic Host Configuration Protocol |
| dm | Device mapper, Linux's stacked block-device framework (dm-verity, dm-crypt, dm-integrity, dm-init) |
| dm-init | Kernel feature that builds device-mapper devices from the command line (`dm-mod.create=`), so no initramfs is needed |
| DT, DTB, DTS, DTBO | Device Tree: hardware description passed to the kernel; blob (binary), source, overlay |
| EFI, UEFI | (Unified) Extensible Firmware Interface |
| EK | Endorsement Key: a TPM's built-in identity key, certified by its manufacturer |
| ELF | Executable and Linkable Format |
| EROFS | Enhanced Read-Only File System |
| FAT | File Allocation Table file system (the boot partition) |
| FIT, ITS, ITB | U-Boot's Flattened Image Tree format, a device-tree-based container for kernel, device tree and signatures; its source (`.its`) and blob (`.itb`) |
| GPT, GUID | GUID Partition Table; Globally Unique Identifier |
| hart | RISC-V hardware thread (one CPU core or thread) |
| HSM | Hardware Security Module: a device that keeps private keys and signs without exposing them |
| initramfs | Initial RAM file system, an early user space loaded with the kernel (not used here) |
| LUKS | Linux Unified Key Setup, the on-disk format for dm-crypt encryption |
| M-mode, S-mode | RISC-V machine mode (firmware: OpenSBI, U-Boot SPL) and supervisor mode (U-Boot proper, Linux) |
| MMIO | Memory-Mapped I/O |
| NV | Non-volatile (TPM storage that survives power-off: indexes, counters) |
| OpenSBI | Reference implementation of the RISC-V SBI firmware, running in M-mode |
| OTA | Over-the-air (update) |
| OTP | One-Time Programmable memory, often eFuses, used to hold key hashes and version minimums |
| PCR | Platform Configuration Register: a TPM register that can only be *extended* (new = hash(old ‖ data)) |
| PKCS#11 | Standard API for cryptographic tokens and HSMs |
| PXE | Preboot Execution Environment (network boot) |
| QEMU `virt` | QEMU's generic, virtual-only RISC-V board |
| RISC-V | Open instruction-set architecture (RISC: Reduced Instruction Set Computer) |
| ROM | Read-Only Memory (here: a SoC boot ROM) |
| RSA | Rivest–Shamir–Adleman public-key algorithm (RSA-2048 signs the FIT images) |
| SBI | RISC-V Supervisor Binary Interface between firmware (M-mode) and OS (S-mode) |
| SHA-256 | Secure Hash Algorithm, 256-bit (image hashes, verity tree, PCR bank) |
| SoC | System on Chip |
| SPL | U-Boot's Secondary Program Loader: a small first stage that loads the rest |
| swtpm | Software TPM emulator connected to QEMU |
| TCG | Trusted Computing Group (TPM and event-log standards, section 10.7); also QEMU's Tiny Code Generator (CPU emulation, section 10.2) |
| TFTP | Trivial File Transfer Protocol |
| TIS | TPM Interface Specification (`tpm_tis` driver, `tpm-tis-device` in QEMU) |
| TPM | Trusted Platform Module |
| UKI | Unified Kernel Image (kernel, initrd and command line in one signed EFI binary) |
| VBE | Verified Boot for Embedded, a family of U-Boot boot methods |
| verity root hash | Top hash of the dm-verity tree; it stands for every block of the root image |
| WSL | Windows Subsystem for Linux |
