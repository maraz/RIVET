# RIVET: RISC-V Image-based Verified-boot Educational Testbed

Manolis Marazakis (Institute of Computer Science - FORTH) | email: maraz@ics.forth.gr
   
Abstract submitted to Image-Based Linux and Boot Integrity Devroom @ FOSDEM 2027 -- Dec. 1, 2026
   
[ <https://uapi-group.org/conferences/conferences/2027-01-30__fosdem-devroom/> ]

---

Image-based operating systems, from Android and ChromeOS to embedded devices, rely on a chain of 
boot-integrity mechanisms: verified boot, file-system integrity, measured boot and A/B updates. Each
mechanism stops only certain attackers, and only while what lies beneath it (firmware, boot loader,
signing keys) can be trusted. Both limits are hard to see in practice. Production stacks are too
large to examine end-to-end, while textbook accounts stop at the mechanisms. For RISC-V, increasingly
popular in teaching and research, we know of no small, open reference that shows how the essential pieces 
are composed, which attacks they stop and where they fail. This work presents a demonstrator of
core concepts of boot integrity in a RISC-V Linux environment, as a base for education and experimentation.

The threat model in this work considers three assets for protection: (i) the code to be executed, (ii) the 
security configuration on the kernel command line, and (iii) evidence of which image has booted. It considers 
two adversary classes: (i) one with offline read-write access to the disk (theft, 'evil maid', and compromised 
update channel scenarios), able to supply well-formed images, self-signed or unsigned; and (ii) one with access to 
the boot-loader console. In this work we assume that the firmware, boot loader, public and signing keys, 
and build host are trusted, not verified. Runtime kernel exploits, hardware and fault attacks, denial of service, 
confidentiality and rollback remain out of scope of this demonstrator. 

RIVET, a scripted testbed that extends a walk-through of the basic steps, is an image-based Alpine Linux running
on QEMU's 'virt' RISC-V machine with Linux v6.18, U-Boot v2026.10 and OpenSBI 1.8. One RSA signature 
over a FIT configuration covers the kernel, its device tree, its command line and, through a dm-verity root hash, 
every block of a read-only EROFS root mounted without an initramfs. Two slots enable A/B updates with fallback, and 
U-Boot records each boot (kernel, device tree, and command line) into a software TPM, whose PCR 1 and PCR 8 values are 
predicted from the build outputs alone. 

Scripted tests show that none of the offline attacks runs modified code: tampered 
blocks trigger a kernel panic; altered, re-signed or unsigned boot images are refused; and a damaged update falls back to 
the previous version. At the stock U-Boot console, two bypasses succeed: booting FIT components directly, and setting 
'bootargs', which replaces the signed command line after verification and boots the genuine image without dm-verity. 
Measured boot records only the second bypass, while a U-Boot build with no prompt closes both.

We relate the results to the UAPI specifications: the root and verity partitions use the Discoverable Partitions types, 
and U-Boot's measurements, which the Linux TPM PCR Registry does not cover, record what booted but not whether it was 
verified. Finally, limitations of the current version of RIVET are identified, with each open gap mapped to a testable 
extension for hands-on coursework and research.

---

RIVET is available, under the 3-clause BSD license, at: https://github.com/maraz/RIVET

---

This work has been supported by the HIGHER project (Funded by HaDEA/EC, under Grant Agreement Nr 101189612).
   
Project website: <https://higher-project.eu>

