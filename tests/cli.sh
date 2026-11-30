#!/usr/bin/env bash
# End-to-end test of every command. Expects `p` on PATH and P_LIB set (or an installed package).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cd "$w"
has() { local out; out=$("${@:2}" 2>&1) || { echo "command failed: ${*:2}: $out"; return 1; }; grep -qF -- "$1" <<<"$out" || { echo "${*:2} -> $out"; return 1; }; }
fails() { if "$@" >/dev/null 2>&1; then echo "should fail: $*"; return 1; fi; }
t() { echo "cli ok: $1"; }

p new demo >/dev/null; cd demo; t new
mkdir ../in_place && (cd ../in_place && p init >/dev/null && has "Hello, in_place!" p run); t init
fails p init; fails p new '../x'; fails p new 'a;b'
has "Hello, demo!" p run; t run
has "built build/demo" p build; has "Hello, demo!" ./build/demo; t build
p compile --static src/main.p -o s >/dev/null && has "Hello, demo!" ./s; rm s; t "compile --static"
has ok p check; t check
has "1 passed, 0 failed" p test; t test
printf 'fn main() {\nif true {\n      print("a {  ")   \n}\nlet s = `x\n   keep   \n`\n}\n' > m.p
fails p fmt --check m.p; p fmt m.p >/dev/null; p fmt --check m.p
grep -qx '        print("a {  ")' m.p; grep -qx '   keep   ' m.p; t fmt
has "0 problem(s)" p lint; printf 'let a = 1 \n' > l.p; fails p lint l.p; t lint
has "hello_message" p tokens src/main.p; t tokens
has "int main" p emit src/main.p; t emit
has "total" p stats; t stats
has "100 libraries" p libs; t libs
has "math_sqrt(x)" p doc math; fails p doc nope; fails p doc '../x'; t doc
has "json_parse(s)" p search json_pa; t search
p add math >/dev/null; test -f lib/math.p; fails p add math; t add
p remove math >/dev/null; test ! -f lib/math.p; fails p remove '../src/main'; t remove
has "3 runs, average" p bench src/main.p 3; fails p bench src/main.p 'x'; t bench
has "Hello, demo!" p watch src/main.p 1; t watch
out=$(printf 'let x = 40\nx + 2\nfn f(n) {\nreturn n * x\n}\nf(2)\nnope\nx = 1\nf(2)\nexit\n' | p repl 2>/dev/null)
grep -qx 42 <<<"$out"; grep -qx 80 <<<"$out"; grep -qx 2 <<<"$out"; grep -q "undefined variable 'nope'" <<<"$out"; t repl
p install --prefix "$w/pre" >/dev/null; has "Hello, demo!" "$w/pre/bin/demo"; t install
p uninstall --prefix "$w/pre" >/dev/null; test ! -e "$w/pre/bin/demo"; t uninstall
export HOME="$w/home"; mkdir "$HOME" "$w/away"
printf 'fn greet(n) { return "yo " + n }\n' > "$w/greet.p"; printf 'import "greet"\nprint(greet("a"))\n' > "$w/away/use.p"
p install "$w/greet.p" >/dev/null; test -f lib/greet.p; fails p install "$w/greet.p"; p install "$w/greet.p" --force >/dev/null; p remove greet >/dev/null; t "install library"
p install "$w/greet.p" --global >/dev/null; has "yo a" p run "$w/away/use.p"; p remove greet --global >/dev/null; fails p run "$w/away/use.p"; t "install --global"
printf 'fn x( {\n' > "$w/broken.p"; fails p install "$w/broken.p"; test ! -e lib/broken.p; cp "$w/greet.p" "$w/json.p"; fails p install "$w/json.p"; fails p install http://example.invalid/a.p; fails p install "$w/nope.p"; t "install refusals"
p deb >/dev/null; has "Package: demo" dpkg-deb --info build/demo_0.1.0_*.deb; t deb
p clean >/dev/null; test ! -e build; t clean
has "libraries" p info; t info
has "gcc" p doctor; t doctor
has "p new NAME" p help; has "re-indent" p help fmt; t help
has "0.10.1" p version; t version
has "selftest ok" p selftest; t selftest
has "Hello, demo!" p src/main.p; fails p frobnicate; fails p clean-nothing

# formatting every library and the compiler must not change the compiled result
[ -d "$root/src" ] || root=/usr/lib/p-lang
mkdir "$w/f" && cp -r "$root/src" "$root/lib" "$w/f/" && cd "$w/f"
p compile src/compiler.p -o before
p fmt src/compiler.p lib/*.p >/dev/null
p fmt --check src/compiler.p lib/*.p
p compile src/compiler.p -o after
cmp before after; t "fmt keeps programs identical"
# only an installed p (no P_LIB) can have a local file hide a system library
if [ -z "${P_LIB:-}" ]; then
    mkdir "$w/s" && cd "$w/s"; printf "fn f() {}\n" > gc.p; printf "import \"gc\"\n" > s.p
    has "used instead of the standard library" p check s.p; t "shadow warning"
fi
echo "CLI TESTS PASSED"
