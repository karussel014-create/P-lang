import "test"
import "math"
import "fs"
import "path"
import "io"
import "strings"
import "datetime"
import "sort"
import "search"
import "map"
import "set"
import "queue"
import "stack"
import "json"
import "csv"
import "xml"
import "base64"
import "hex"
import "hash"
import "crypto"
import "regex"
import "fmt"
import "shell"
import "process"
import "async"
import "server"
import "client"
import "udp"
import "dns"
import "url"
import "db"
import "matrix"
import "vm"
import "ast"
import "token"
import "audio"
import "image"
import "plugin"
import "thread"
import "cache"
import "log"
import "gc"
import "c_file"
import "net"

test_near(math_sqrt(16), 4, "math_sqrt")
test_near(math_pow(2, 10), 1024, "math_pow")
let f = tmp_path()
let h = fs_open(f, "w")
fs_write(h, "hello")
fs_close(h)
h = fs_open(f, "r")
test_str(fs_read(h, 100), "hello", "fs write/read")
fs_close(h)
let fd = c_file_open(f)
test_str(c_file_read(fd, 3), "hel", "c_file read")
c_file_close(fd)
test_eq(fs_remove(f), 0, "fs_remove")
test_str(path_basename("/a/b/c.txt"), "c.txt", "path_basename")
test_str(path_dirname("/a/b/c.txt"), "/a/b", "path_dirname")
test_str(strings_upper("abc"), "ABC", "strings_upper")
test_str(datetime_iso(0), "1970-01-01T00:00:00Z", "datetime_iso")
test_eq(search_binary(sort_ints([5, 2, 9, 1]), 9), 3, "sort+search")
let mp = map_new()
map_set(mp, "a", 1)
map_set(mp, "a", 2)
test_eq(map_get(mp, "a") * 10 + map_size(mp), 21, "map")
test_eq(set_size(set_union(["a", "b"], ["b", "c"])), 3, "set")
let q = queue_new()
queue_push(q, 1)
queue_push(q, 2)
test_eq(queue_pop(q) * 10 + queue_pop(q), 12, "queue")
test_eq(stack_peek([1, 2, 3]), 3, "stack")
test_str(json_string("a\"b\n"), "\"a\\\"b\\u000a\"", "json_string")
test_str(csv_row(["a", "b,c"]), "a,\"b,c\"", "csv_row")
test_str(xml_escape("<&>"), "&lt;&amp;&gt;", "xml_escape")
test_str(base64_encode("hello"), "aGVsbG8=", "base64_encode")
test_str(base64_roundtrip("P language!?"), "P language!?", "base64 roundtrip")
test_str(hex_decode(hex_encode("Hi")), "Hi", "hex")
test_eq(hash_fnv1a("a"), 3826002220, "fnv1a known value")
test_eq(len(crypto_token()), 64, "crypto_token")
test_str(regex_find("ab123cd", "[0-9]+"), "123", "regex_find")
test_str(fmt_fixed(3.14159, 2), "3.14", "fmt_fixed")
test_str(shell_capture("printf %s " + shell_quote("it's $HOME")), "it's $HOME", "shell_quote")
test_eq(process_run("exit 7"), 7, "process_run")
test_eq(async_await(async_start("exit 3")), 3, "async")
let srv = server_start(38471)
test_true(srv >= 0, "server_start")
let c = client_open("localhost", 38471)
client_send(c, "ping")
test_str(server_once(srv, "pong"), "ping", "server receives")
test_true(find(client_recv(c), "pong") > 0, "client gets reply")
client_close(c)
server_close(srv)
let u = udp_bind(38472)
let uc = udp_connect("127.0.0.1", 38472)
udp_send(uc, "dgram")
test_str(udp_recv(u, 100), "dgram", "udp")
test_str(dns_localhost(), "127.0.0.1", "dns")
test_true(net_is_ipv4("10.0.0.1"), "net")
test_str(url_host("https://x.org:8/a?b=1"), "x.org:8", "url_host")
let d = tmp_path()
db_put(d, "k", "v1")
db_put(d, "k", "v2")
test_str(db_get(d, "k"), "v2", "db")
db_drop(d)
test_eq(matrix_trace(matrix_mul([[1, 2], [3, 4]], matrix_identity(2))), 5, "matrix")
let code = []
bytecode_push(code, 6)
bytecode_push(code, 7)
bytecode_op(code, "mul")
test_eq(vm_run(code), 42, "vm")
test_eq(ast_eval(ast_op("+", ast_num(2), ast_num(3))), 5, "ast")
test_eq(len(token_split("let x = 42")), 4, "token")
let w = tmp_path()
audio_tone(w, 440.0, 100)
test_eq(len(shell_capture("stat -c %s " + shell_quote(w))) > 0 and int(shell_capture("stat -c %s " + shell_quote(w))) == audio_file_size(100), true, "audio wav size")
test_true(image_save_pgm(image_new(2, 2), w), "image")
shell("rm -f " + shell_quote(w))
let lm = plugin_libm()
test_near(plugin_call_double(plugin_symbol(lm, "sqrt"), 81), 9, "plugin dlsym")
let mx = thread_mutex()
test_eq(thread_lock(mx) + thread_unlock(mx), 0, "thread mutex")
let ch = cache_new()
cache_put(ch, "k", 5, 60)
test_eq(cache_get(ch, "k"), 5, "cache")
let ar = gc_arena()
gc_alloc(ar, 64)
gc_release(ar)
test_eq(gc_count(ar), 0, "gc")
print("ALL LIB TESTS PASSED")
