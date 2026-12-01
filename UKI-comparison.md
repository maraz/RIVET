
UEFI (implemented by U-Boot): a boot-menu entry keeps the command line in a plain editable file. 
UKI: moves it into the signed binary.
RIVET: moves it into the signed device tree. 

- systemd-stub: ignores a command-line passed in at boot (when Secure Boot = on and UKI has its own)
- U-Boot: replaces the signed command line with bootargs, after signature check.


