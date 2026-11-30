#!/usr/bin/env bash
# wss and authenticated mail against local TLS servers with a throwaway certificate.
set -euo pipefail
command -v openssl >/dev/null && command -v curl >/dev/null || { echo "TLS tests skipped (needs openssl and curl)"; exit 0; }
w=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$w"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext "subjectAltName=DNS:localhost" -keyout "$w/k.pem" -out "$w/c.pem" 2>/dev/null

# ---- wss: openssl terminates TLS and relays to a P websocket server ----
cat > "$w/server.p" <<'P'
import "tcp"
import "ws"
let fd = tcp_listen(38500)
write_file(args()[0], "ready")
let c = tcp_accept(fd)
let req = tcp_recv(c, 4096)
let at = find(req, "Sec-WebSocket-Key: ") + 19
let rest = substr(req, at, len(req))
tcp_send(c, "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: " + ws_accept_key(substr(rest, 0, find(rest, "\r"))) + "\r\n\r\n")
let m = ws_recv(c)
let reply = "secure echo " + m
tcp_send(c, chr(129) + chr(len(reply)) + reply)
tcp_recv(c, 64)
P
cat > "$w/client.p" <<'P'
import "ws"
let s = wss_connect(args()[0], 38501, "/chat")
if s < 0 { print("refused") }
else {
    ws_send(s, "hello")
    print(ws_recv(s))
    ws_close(s)
}
P
p compile "$w/server.p" -o "$w/server"; p compile "$w/client.p" -o "$w/client"
tls_front() { # TLS port 38501 -> plain port 38500, one connection
  rm -f "$w/in" "$w/out"; mkfifo "$w/in" "$w/out"
  openssl s_server -quiet -naccept 1 -accept 127.0.0.1:38501 -cert "$w/c.pem" -key "$w/k.pem" <"$w/in" >"$w/out" 2>/dev/null & local tls=$!
  exec 3<>/dev/tcp/127.0.0.1/38500
  cat <&3 >"$w/in" & local up=$!
  cat <"$w/out" >&3 & local down=$!
  trap "kill $tls $up $down 2>/dev/null || true; exit 0" TERM
  wait
}
run_wss() { # host, certificate file
  rm -f "$w/ready"
  "$w/server" "$w/ready" & local server=$!
  while [ ! -f "$w/ready" ]; do sleep 0.05; done
  tls_front & local front=$!
  sleep 0.7
  SSL_CERT_FILE="$2" timeout 15 "$w/client" "$1" || true
  kill $server $front 2>/dev/null || true
  pkill -f "accept 127.0.0.1:38501" 2>/dev/null || true
  wait $server $front 2>/dev/null || true
  sleep 0.3
}
out=$(run_wss localhost "$w/c.pem"); [ "$out" = "secure echo hello" ] || { echo "wss failed: $out"; exit 1; }
out=$(run_wss localhost /dev/null);  [ "$out" = refused ] || { echo "untrusted certificate accepted: $out"; exit 1; }
out=$(run_wss 127.0.0.1 "$w/c.pem"); [ "$out" = refused ] || { echo "wrong host name accepted: $out"; exit 1; }
echo "WSS OK (echo over TLS; untrusted certificate and wrong host refused)"

# ---- authenticated mail: a TLS SMTP server that checks the login ----
smtp_server() {
  rm -f "$w/min" "$w/mout"; mkfifo "$w/min" "$w/mout"
  openssl s_server -quiet -naccept 1 -accept 127.0.0.1:38502 -cert "$w/c.pem" -key "$w/k.pem" <"$w/min" >"$w/mout" 2>/dev/null & local tls=$!
  trap "kill $tls 2>/dev/null || true; exit 0" TERM
  local in out line data=
  exec {out}>"$w/min" {in}<"$w/mout"
  say() { printf '%s\r\n' "$1" >&"$out"; }
  # s_server holds this until a client has connected
  say "220 test ESMTP"
  while IFS= read -r -t 10 line <&"$in"; do
    line=${line%$'\r'}; printf '%s\n' "$line" >> "$w/smtp.log"
    if [ -n "$data" ]; then [ "$line" = . ] && { data=; say "250 queued"; }; continue; fi
    case $line in
      EHLO*) say "250-test"; say "250 AUTH PLAIN" ;;
      "AUTH PLAIN"*) token=${line#AUTH PLAIN }
        [ "$token" = "$line" ] && { say "334 "; IFS= read -r -t 10 token <&"$in"; token=${token%$'\r'}; echo "$token" >> "$w/smtp.log"; }
        if [ "$token" = "$(printf '\0%s\0%s' ana 'p@ss "w" \ord' | base64)" ]; then say "235 ok"; echo AUTH-OK >> "$w/smtp.log"; else say "535 no"; fi ;;
      MAIL*|RCPT*) say "250 ok" ;;
      DATA) data=1; say "354 go" ;;
      QUIT) say "221 bye"; break ;;
      *) say "502 no" ;;
    esac
  done
  sleep 0.3; kill $tls 2>/dev/null || true
}
cat > "$w/mail.p" <<'P'
import "mail"
let password = args()[0]
print(mail_send_auth("smtps://localhost:38502", "ana", password, "ana@x.org", "bo@y.org", "Report", "line one\n.hidden dot"))
P
send() { : > "$w/smtp.log"; smtp_server & local s=$!; sleep 0.5; no_proxy=localhost CURL_CA_BUNDLE="$w/c.pem" timeout 40 p run "$w/mail.p" "$1"; kill $s 2>/dev/null || true; pkill -f "accept 127.0.0.1:38502" 2>/dev/null || true; wait $s 2>/dev/null || true; sleep 0.3; }
out=$(send 'p@ss "w" \ord'); [ "$out" = 1 ] || { echo "mail failed: $out"; cat "$w/smtp.log"; exit 1; }
grep -q AUTH-OK "$w/smtp.log"; grep -q '^RCPT TO:<bo@y.org>' "$w/smtp.log"; grep -q '^Subject: Report' "$w/smtp.log"; grep -qF '..hidden dot' "$w/smtp.log"
out=$(send wrong); [ "$out" = 0 ] || { echo "wrong password reported success"; exit 1; }
echo "AUTHENTICATED MAIL OK (login, delivery over TLS, wrong password reported)"
