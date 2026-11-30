#!/usr/bin/env python3
"""Predict the PCR values U-Boot produces for a given boot image.
usage: ./predict-pcr.py out/Image.gz out/os-<version>.dtb"""
import hashlib, sys

def sha(data):
    return hashlib.sha256(data).digest()

def extend(pcr, digest):
    return hashlib.sha256(pcr + digest).digest()

kernel = open(sys.argv[1], "rb").read()
dtb = open(sys.argv[2], "rb").read()

# PCR 8: one event, the kernel exactly as stored in the boot image
pcr8 = extend(bytes(32), sha(kernel))

# PCR 1: device tree as stored in the boot image, then U-Boot's (empty)
# bootargs variable, then the separator event
pcr1 = bytes(32)
for digest in (sha(dtb), sha(b"\x00"), sha(b"\xff\xff\xff\xff")):
    pcr1 = extend(pcr1, digest)

print("PCR1", pcr1.hex().upper())
print("PCR8", pcr8.hex().upper())
