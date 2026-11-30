#!/usr/bin/env bash
set -euo pipefail
command -v openssl >/dev/null && command -v curl >/dev/null || { echo "HTTPS test skipped (needs openssl and curl)"; exit 0; }
w=$(mktemp -d); pid=; trap 'kill $pid 2>/dev/null || true; rm -rf "$w"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext "subjectAltName=DNS:localhost" -keyout "$w/k.pem" -out "$w/c.pem" 2>/dev/null
openssl s_server -quiet -www -accept 127.0.0.1:38490 -cert "$w/c.pem" -key "$w/k.pem" >/dev/null 2>&1 & pid=$!
sleep 1
printf 'import "https"\nlet r = https_get("https://localhost:38490/")\nif find(r, "<HTML>") >= 0 { print("trusted") } else { print("refused") }\n' > "$w/h.p"
[ "$(no_proxy=localhost CURL_CA_BUNDLE="$w/c.pem" p run "$w/h.p")" = trusted ]
[ "$(no_proxy=localhost p run "$w/h.p" 2>/dev/null)" = refused ]
echo "HTTPS OK (trusted certificate accepted, unknown certificate refused)"
# p install from an https address, served by the same kind of local server
kill $pid; mkdir "$w/web" "$w/proj"; printf 'fn greet() { return "from the web" }\n' > "$w/web/greet.p"
(cd "$w/web" && exec openssl s_server -quiet -WWW -accept 127.0.0.1:38491 -cert "$w/c.pem" -key "$w/k.pem" >/dev/null 2>&1) & pid=$!
sleep 1
cd "$w/proj"; p init >/dev/null
no_proxy=localhost p install https://localhost:38491/greet.p >/dev/null 2>&1 && exit 1
no_proxy=localhost CURL_CA_BUNDLE="$w/c.pem" p install https://localhost:38491/greet.p >/dev/null
printf 'import "greet"\nprint(greet())\n' > u.p
[ "$(p run u.p)" = "from the web" ]
echo "INSTALL OVER HTTPS OK"
