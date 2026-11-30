#!/usr/bin/env bash
# Everything: bootstrap, library compile check, behaviour, language, errors, GC.
set -euo pipefail
cd "$(dirname "$0")"
gcc src/gen.c -o gen -O2
./gen
./self_host.sh
./check_libs.sh
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"; cp p1 "$t/bin/p"
export PATH="$t/bin:$PATH" P_LIB="$PWD/lib"
p run tests/libs.p
printf 'typed\n5\n' | p run tests/libs_full.p go -v
for f in lang lang2 lang3 lang4 lang5; do
  ./p0 run "tests/$f.p" > "$t/i"; p run "tests/$f.p" > "$t/c"; diff "$t/i" "$t/c"
done
echo "PARITY OK"
err() { printf '%b' "$1" > "$t/e.p"; out=$(p run "$t/e.p" 2>&1) && return 1; grep -qF "$2" <<<"$out" || { echo "wrong error: $out"; return 1; }; }
err 'print(nope)\n' "e.p:1: undefined variable 'nope'"
err 'fn f(a) {}\nf()\n' "'f' takes 1 argument(s), got 0"
err 'foo()\n' "unknown function 'foo'"
err 'break\n' "break outside a loop"
err 'let a = [1]\nprint(a[5])\n' "runtime error at e.p:2: index out of range"
err 'let x = 1\nx()\n' "not a function"
err 'fn r() { r() }\nr()\n' "recursion too deep"
err 'throw "boom"\n' "uncaught error at e.p:1: boom"
err 'class B extends Missing {}\n' "must extend a class defined earlier"
echo "ERROR MESSAGES OK"
p compile tests/stress_collector.p -o "$t/gc"
"$t/gc"
P_GC_STRESS=1 p compile tests/lang2.p -o "$t/l2" && P_GC_STRESS=1 "$t/l2" >/dev/null
tests/https.sh
tests/tls.sh
p run tests/threads.p
p run tests/sqlite.p
tests/cli.sh
echo "ALL TESTS PASSED"
