#!/usr/bin/env bash
# Compile every library on its own, then all 100 together (name collisions).
cd "$(dirname "$0")"
t=$(mktemp -d); fail=0; all="$t/all.p"; : > "$all"
for f in lib/*.p; do
  n=$(basename "$f" .p)
  printf 'import "%s"\nprint("ok")\n' "$n" > "$t/one.p"
  echo "import \"$n\"" >> "$all"
  lines=$(wc -l < "$f")
  if ! P_LIB="$PWD/lib" ./p1 compile "$t/one.p" -o "$t/one" > "$t/log" 2>&1; then echo "FAIL $n"; grep -m4 -E 'error|^p:' "$t/log"; fail=1; fi
  if [ "$lines" -lt 10 ]; then echo "SHORT $n $lines"; fi
  grep -qE 'c_(call|do|take)\(' "$f" || echo "NOCCALL $n"
done
echo 'print("all 100 linked")' >> "$all"
if P_LIB="$PWD/lib" ./p1 compile "$all" -o "$t/all" > "$t/log" 2>&1; then "$t/all"; else grep -m10 -E 'error|^p:' "$t/log"; fail=1; fi
rm -rf "$t"
[ $fail = 0 ] && echo "LIB CHECK PASSED"
