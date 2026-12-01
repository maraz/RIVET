#!/bin/sh -e
# usage: ./part.sh write <partition-name> <file> | ./part.sh start <partition-name> | ./part.sh table
# Works on disk.img in the current directory. write refuses a file larger than the partition:
# dd would carry on into the next one (another slot) and report success. table lists the
# partitions with their type UUIDs, names and attributes.
usage() { echo "usage: $0 write <partition-name> <file> | $0 start <partition-name> | $0 table" >&2; exit 2; }
fail() { echo "$0: $*" >&2; exit 1; }
# get NAME KEY: the start= or size= value, in sectors, of the GPT partition named NAME.
# sfdisk -d ends the name="..." field with a comma when attrs= follows it.
get() { sfdisk -d disk.img | awk -v n="\"$1\"" -v k="$2=" '{for(i=1;i<=NF;i++){x=$i; sub(/,$/,"",x); if(x=="name="n) f=1}} f{for(i=1;i<=NF;i++) if($i==k){gsub(",","",$(i+1)); print $(i+1); exit}}'; }
start() {
  [ -f disk.img ] || fail "no disk.img in $PWD"
  S=$(get "$1" start); [ -n "$S" ] || fail "disk.img has no partition named '$1'"
}
case $1 in
  start) [ $# -eq 2 ] || usage; start "$2"; echo "$S" ;;
  table) [ $# -eq 1 ] || usage; [ -f disk.img ] || fail "no disk.img in $PWD"
         sfdisk -l -o Device,Size,Type-UUID,Type,Name,Attrs disk.img | sed -n '/^Device/,$p' ;;
  write) [ $# -eq 3 ] || usage; start "$2"
         [ -f "$3" ] || fail "$3 is not a file"
         N=$(( $(get "$2" size) * 512 )); L=$(stat -c %s "$3")
         [ "$L" -le "$N" ] || fail "$3 ($L bytes) does not fit in $2 ($N bytes)"
         dd if="$3" of=disk.img bs=512 seek="$S" conv=notrunc status=none; echo "wrote $3 to $2 at sector $S" ;;
  *) usage ;;
esac
