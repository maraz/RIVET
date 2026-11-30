#!/bin/sh -e
# usage: ./part.sh write <partition-name> <file> | ./part.sh start <partition-name>
start() { sfdisk -d disk.img | awk -v n="\"$1\"" '{for(i=1;i<=NF;i++) if($i=="name="n) f=1} f{for(i=1;i<=NF;i++) if($i=="start="){gsub(",","",$(i+1)); print $(i+1); exit}}'; }
case $1 in
  start) start "$2" ;;
  write) S=$(start "$2"); [ -n "$S" ]; dd if="$3" of=disk.img bs=512 seek="$S" conv=notrunc status=none; echo "wrote $3 to $2 at sector $S" ;;
esac
