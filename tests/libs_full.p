# the libraries not covered by tests/libs.p
import "test"
import "io"
import "os"
import "sys"
import "random"
import "time"
import "c"
import "c_math"
import "c_string"
import "c_stdio"
import "c_stdlib"
import "c_socket"
import "c_process"
import "c_mem"
import "array"
import "list"
import "yaml"
import "toml"
import "json"
import "map"
import "sort"
import "http"
import "https"
import "ws"
import "ftp"
import "mail"
import "request"
import "fetch"
import "server"
import "thread"
import "api"
import "args"
import "env"
import "config"
import "log"
import "debug"
import "bench"
import "build"
import "pkg"
import "exec"
import "term"
import "parse"
import "lint"
import "compile"
import "type"
import "error"
import "collections"
import "color"
import "ui"
import "cli"
import "prompt"
import "table"
import "progress"
import "canvas"
import "game"
import "physics"
import "vector"
import "ml"
import "ai"
import "sqlite"
import "mysql"
import "hash"
import "hex"
import "base64"
import "shell"
import "tcp"

fn ok(v, name) { test_true(v, name) }
fn double(x) { return x * 2 }
fn even(x) { return x % 2 == 0 }
fn plus(a, b) { return a + b }
fn slow(x) { return {n: x, sq: x * x} }

ok(io_write("") >= 0 and io_flush() == 0, "io")
ok(os_pid() > 1 and os_setenv("PT", "1") == 0 and os_getenv("PT") == "1", "os")
ok(sys_cpus() >= 1 and len(sys_hostname()) > 0, "sys")
random_seed(1)
let r = random_range(5, 10)
ok(r >= 5 and r < 10, "random")
ok(time_now() > 1700000000 and time_ms() > 0, "time")
ok(c_abs(-4) == 4 and c_atoi("12") == 12, "c")
ok(c_math_round(2.6) == 3 and c_math_hypot(3, 4) == 5.0, "c_math")
ok(c_string_len("abc") == 3 and c_string_str("hello", "ll") == "llo", "c_string")
let tf = c_stdio_tmpfile()
ok(c_stdio_tell(tf) == 0 and c_stdio_close(tf) == 0, "c_stdio")
ok(c_stdlib_strtol("ff", 16) == 255, "c_stdlib")
let s = c_socket_tcp()
ok(s >= 0 and c_socket_close(s) == 0, "c_socket")
let child = c_process_fork()
if child == 0 { c_process_exit(4) }
ok(c_process_wait(child) == 4, "c_process")
let mem = c_mem_alloc(16)
c_mem_put(mem, "abc")
ok(c_mem_text(mem) == "abc", "c_mem")
c_mem_free(mem)
ok(array_sum(array_map([1, 2, 3], double)) == 12 and len(array_filter([1, 2, 3, 4], even)) == 2 and array_reduce([1, 2, 3], plus, 0) == 6, "array")
ok(join(list_sorted([3, 1, 2]), "") == "123" and list_index([5, 6], 6) == 1, "list")
let big = []
for i in 0..20000 { push(big, (i * 7919) % 20011) }
ok(sort_is_sorted(sort_ints(big)), "sort 20000")
let mp = {b: 2, a: 1}
ok(join(map_sorted_keys(mp), "") == "ab" and map_remove(mp, "a") and map_size(mp) == 1, "map")
ok(yaml_key("name: p") == "name" and yaml_value("name: p") == "p", "yaml")
ok(toml_read_int(toml_int("port", 80)) == 80, "toml")

let doc = "{\"a\":[1,2.5,true,null,\"x\\u00e9\\ud83d\\ude00\"],\"b\":{\"c\":-3}}"
let j = json_parse(doc)
ok(j.a[0] == 1 and j.a[1] == 2.5 and j.a[2] == 1 and j.a[3] == nil and len(j.a[4]) == 7 and j.b.c == -3, "json parse")
ok(json_encode(json_parse("{\"k\":[1,{\"z\":\"q\"}]}")) == "{\"k\":[1,{\"z\":\"q\"}]}", "json round trip")
for bad in ["", "{", "[1,]", "{\"a\" 1}", "01x", "\"abc", "tru", "[1] 2", "nan"] { ok(not json_try(bad).ok, "json rejects " + bad) }

ok(thread_map(slow, [2, 3, 4])[2].sq == 16, "thread_map")

let web = server_start(38481)
fn hello(req) { return "hi " + str(find(req, "GET /x") == 0) }
let srv = thread_spawn(serve_three, web)
fn serve_three(fd) { return server_serve(fd, hello, 3) }
os_setenv("no_proxy", "127.0.0.1,localhost")
ok(http_get("http://127.0.0.1:38481/x") == "hi 1", "http_get")
ok(http_status("http://127.0.0.1:38481/y") == 200, "http_status")
ok(api_get("http://127.0.0.1:38481", "x") == "hi 1", "api_get")
ok(thread_join(srv) == 3, "server_serve")
server_close(web)
ok(https_is_secure("https://a") and not https_is_secure("http://a") and https_available(), "https helpers")
ok(ftp_is_url("ftp://h/f") and ftp_reply_code("220 hi") == 220, "ftp helpers")

fn fake_smtp(fd) {
    let c = tcp_accept(fd)
    let got = []
    let data = false
    tcp_send(c, "220 x\r\n")
    while true {
        let m = tcp_recv(c, 4096)
        if m == "" { break }
        push(got, m)
        if data { tcp_send(c, "250 ok\r\n") data = false }
        else if find(m, "DATA") == 0 { tcp_send(c, "354 go\r\n") data = true }
        else if find(m, "QUIT") == 0 { tcp_send(c, "221 bye\r\n") break }
        else if find(m, "EHLO") == 0 { tcp_send(c, "250-a\r\n250 b\r\n") }
        else { tcp_send(c, "250 ok\r\n") }
    }
    return join(got, "")
}
let mfd = tcp_listen(38482)
let mt = thread_spawn(fake_smtp, mfd)
ok(mail_send("127.0.0.1", 38482, "a@x.org", "b@y.org", "hey", "line1\n.dot"), "mail_send")
let sent = thread_join(mt)
ok(find(sent, "RCPT TO:<b@y.org>") > 0 and find(sent, "\r\n..dot\r\n.\r\n") > 0, "mail transcript")
ok(not mail_send("127.0.0.1", 38482, "a@x.org", "b@y.org", "x\r\nBcc: z@z", "body"), "mail header injection refused")
tcp_close(mfd)

fn fake_ws(fd) {
    let c = tcp_accept(fd)
    let req = tcp_recv(c, 4096)
    let at = find(req, "Sec-WebSocket-Key: ") + 19
    let key = substr(req, at, at + find(substr(req, at, len(req)), "\r"))
    tcp_send(c, "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: " + ws_accept_key(key) + "\r\n\r\n")
    let m = ws_recv(c)
    let reply = "echo:" + substr(m, 0, 5)
    tcp_send(c, chr(129) + chr(len(reply)) + reply)
    return len(m)
}
let wfd = tcp_listen(38483)
let wt = thread_spawn(fake_ws, wfd)
let ws = ws_connect("127.0.0.1", 38483, "/")
let long = []
for i in 0..3000 { push(long, "z") }
ok(ws >= 0 and ws_send(ws, "hello" + join(long, "")), "ws send")
ok(ws_recv(ws) == "echo:hello", "ws recv")
ok(thread_join(wt) == 3005, "ws long frame")
ws_close(ws)
tcp_close(wfd)

ok(request_path(request_build("GET", "h", "/p", "")) == "/p", "request")
let tmp = tmp_path()
write_file(tmp, "a=1\nname=p\n")
ok(fetch_text("file://" + tmp) == "a=1\nname=p\n", "fetch")
ok(config_get(config_load(tmp), "name", "") == "p", "config")
ok(args_count() == 2 and args_get(0, "") == "go" and args_flag("-v"), "args")
ok(cli_command() == "go" and cli_has("-v"), "cli")
ok(env_or("NO_SUCH_VAR_P", "d") == "d", "env")
ok(log_to_file(tmp, "logged") and find(read_file(tmp), "logged") > 0, "log")
ok(debug_errno() >= 0, "debug")
let t0 = bench_start()
ok(bench_ns(t0) >= 0, "bench")
ok(exec_output("echo hi") == "hi\n" and exec_can("/bin/sh"), "exec")
ok(term_width() > 0 and not (term_height() < 1), "term")
ok(parse_int("42") == 42 and parse_trim("  a ") == "a" and parse_is_int("7"), "parse")
ok(join(lint_line("a\t "), ",") == "tab,trailing" and lint_braces("{{}}") and not lint_braces("}{"), "lint")
ok(type_looks_int("12") and not type_looks_int("1a") and type_is_nil(nil), "type")
ok(error_message(error_new("m")) == "m" and len(error_text(2)) > 0, "error")
ok(len(collections_chunk(collections_range(0, 5), 2)) == 3 and len(collections_unique([1, 1, 2])) == 2, "collections")
ok(color_hex(255, 0, 16) == "#ff0010" and len(color_red("x")) > 1, "color")
ok(find(ui_box("hi"), "| hi ") > 0, "ui")
ok(prompt_ask("") == "typed" and prompt_int("") == 5, "prompt")
ok(find(table_render([["a", "b"], [1, 2]], 3), "1   | 2") > 0, "table")
ok(progress_bar(1, 2, 4) == "[##..]" and progress_percent(1, 4) == 25, "progress")
let cv = canvas_new(3, 1)
canvas_hline(cv, 0, 0, 2, "#")
ok(canvas_render(cv) == "## ", "canvas")
ok(game_wrap(-1, 5) == 4 and game_collide(0, 0, 2, 2, 1, 1, 2, 2), "game")
ok(physics_velocity(0, 2, 3) == 6 and physics_force(2, 3) == 6, "physics")
ok(vector_dot(vector_cross([1, 0, 0], [0, 1, 0]), [0, 0, 1]) == 1, "vector")
test_near(ml_slope([1, 2, 3], [2, 4, 6]), 2.0, "ml")
ok(ai_argmax(ai_softmax([1, 3, 2])) == 1 and ai_relu(-2) == 0, "ai")
ok(sqlite_quote("it's") == "'it''s'" and mysql_quote("a'b") == "'a\\'b'", "sql quoting")

write_file(tmp + ".p", "print(\"built\")\n")
ok(compile_p(tmp + ".p", tmp + ".bin") == 0 and shell_capture(tmp + ".bin") == "built\n", "compile")
ok(build_stale(tmp + ".p", tmp + ".none") and build_p(tmp + ".p", tmp + ".bin2") == 0 and build_clean(tmp + ".bin2") == 0, "build")
ok(pkg_path("math") == "/usr/lib/p-lang/lib/math.p", "pkg")
shell("rm -f " + shell_quote(tmp) + " " + shell_quote(tmp) + ".*")
let tmp_hash = tmp_path()
ok(ws_accept_key("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "ws accept key (RFC 6455 example)")
ok(hash_sha1("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d", "sha1")
ok(hash_sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256")
let long_text = []
for i in 0..1000 { push(long_text, "p") }
write_file(tmp_hash, join(long_text, ""))
ok(shell_capture("sha256sum " + shell_quote(tmp_hash)) == hash_sha256(join(long_text, "")) + "  " + tmp_hash + "\n", "sha256 long input")
ok(len(base64_decode(base64_encode(chr(0) + "a" + chr(0)))) == 3, "base64 binary")
shell("rm -f " + shell_quote(tmp_hash))

fn fake_ftp(ctl) {
    let c = tcp_accept(ctl)
    let data = tcp_listen(38485)
    tcp_send(c, "220 hi\r\n")
    while true {
        let m = tcp_recv(c, 512)
        if m == "" { break }
        if find(m, "USER") == 0 { tcp_send(c, "230 ok\r\n") }
        else if find(m, "PWD") == 0 { tcp_send(c, "257 \"/\"\r\n") }
        else if find(m, "EPSV") == 0 { tcp_send(c, "229 Entering Extended Passive Mode (|||38485|)\r\n") }
        else if find(m, "TYPE") == 0 { tcp_send(c, "200 ok\r\n") }
        else if find(m, "SIZE") == 0 { tcp_send(c, "213 9\r\n") }
        else if find(m, "RETR") == 0 {
            let d = tcp_accept(data)
            tcp_send(c, "150 sending\r\n")
            tcp_send(d, "from ftp\n")
            tcp_close(d)
            tcp_send(c, "226 done\r\n")
        } else if find(m, "QUIT") == 0 { tcp_send(c, "221 bye\r\n") break }
        else { tcp_send(c, "502 no\r\n") }
    }
    return 1
}
let ctl = tcp_listen(38484)
let ft = thread_spawn(fake_ftp, ctl)
let fout = tmp_path()
ok(ftp_get("ftp://127.0.0.1:38484/file.txt", fout) == 0 and read_file(fout) == "from ftp\n", "ftp_get against a local server")
thread_join(ft)
tcp_close(ctl)
shell("rm -f " + shell_quote(fout))

let plain = tcp_listen(38486)
fn no_tls(fd) {
    let c = tcp_accept(fd)
    tcp_send(c, "220 x\r\n")
    let got = []
    while true {
        let m = tcp_recv(c, 512)
        if m == "" { break }
        push(got, m)
        if find(m, "EHLO") == 0 { tcp_send(c, "250 x\r\n") } else { tcp_send(c, "502 no\r\n") }
        if find(m, "QUIT") == 0 { break }
    }
    return join(got, "")
}
let nt = thread_spawn(no_tls, plain)
ok(not mail_send_auth("smtp://127.0.0.1:38486", "u", "secret-pw", "a@x.org", "b@y.org", "s", "b"), "mail_send_auth refuses a server without TLS")
let seen = thread_join(nt)
ok(find(seen, "AUTH") < 0 and find(seen, "secret-pw") < 0, "no credentials sent without TLS")
tcp_close(plain)
print("ALL FULL TESTS PASSED")
