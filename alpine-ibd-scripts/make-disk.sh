#!/bin/sh -e
# Create an empty GPT disk: one boot partition and two root/verity slot pairs.
# Root and verity partitions carry the Discoverable Partitions Specification types for
# RISC-V 64 (root, root verity) and its read-only flag (GUID:60). Nothing in the boot path
# reads them: U-Boot loads the boot partition by number, dm-init finds the others by name.
truncate -s 512M disk.img
sfdisk -q disk.img <<PART
label: gpt
name=boot,     size=64MiB,  type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7
name=root-a,   size=160MiB, type=72EC70A6-CF74-40E6-BD49-4BDA08E8F224, attrs="GUID:60"
name=verity-a, size=16MiB,  type=B6ED5582-440B-4209-B8DA-5FF7C419EA3D, attrs="GUID:60"
name=root-b,   size=160MiB, type=72EC70A6-CF74-40E6-BD49-4BDA08E8F224, attrs="GUID:60"
name=verity-b, size=16MiB,  type=B6ED5582-440B-4209-B8DA-5FF7C419EA3D, attrs="GUID:60"
PART
truncate -s 64M boot.fat && mkfs.vfat -n BOOT boot.fat >/dev/null
"$(dirname "$0")/part.sh" table
