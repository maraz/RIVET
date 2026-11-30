#!/bin/sh -e
# Create an empty GPT disk: one boot partition and two root/verity slot pairs.
truncate -s 512M disk.img
sfdisk -q disk.img <<PART
label: gpt
name=boot,     size=64MiB,  type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7
name=root-a,   size=160MiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4
name=verity-a, size=16MiB,  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4
name=root-b,   size=160MiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4
name=verity-b, size=16MiB,  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4
PART
truncate -s 64M boot.fat && mkfs.vfat -n BOOT boot.fat >/dev/null
sfdisk -l disk.img
