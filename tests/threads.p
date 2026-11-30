import "test"
import "thread"
import "time"
import "process"

fn ok(v, name) { test_true(v, name) }
let shared = [0]
let lock = thread_mutex()
fn count(n) {
    for i in 0..n { thread_lock(lock) shared[0] = shared[0] + 1 thread_unlock(lock) }
    return thread_id()
}
let ids = thread_map(count, [20000, 20000, 20000, 20000])
ok(shared[0] == 80000, "threads share memory, mutex counts " + str(shared[0]))
ok(ids[0] != ids[1], "distinct thread ids")

# every thread allocates heavily while the collector stops the others
fn churn(seed) {
    let keep = []
    let m = {}
    for i in 0..60000 {
        let o = {id: i, tag: "t" + str(seed) + "-" + str(i), list: [i, str(i)]}
        if i % 500 == 0 { push(keep, o) m["k" + str(i)] = o.tag }
    }
    for j in 0..len(keep) {
        let o = keep[j]
        if o.id != j * 500 or o.tag != "t" + str(seed) + "-" + str(o.id) or o.list[1] != str(o.id) or m["k" + str(o.id)] != o.tag { return 0 }
    }
    return len(keep)
}
let results = thread_map(churn, [1, 2, 3, 4, 5, 6])
for r in results { ok(r == 120, "no corruption under concurrent collection") }

# results are real values, not copies
let box = {n: 0}
thread_join(thread_spawn(fn() { box.n = 42 }, nil))
ok(box.n == 42, "closure runs in a thread and changes shared data")
let total = 0
thread_join(thread_spawn(fn() { total = total + 5 }, nil))
ok(total == 5, "thread changes a captured global")

# errors travel to the joiner
let caught = ""
try { thread_join(thread_spawn(fn(x) { throw "bad " + x }, "input")) } catch e { caught = e }
ok(caught == "bad input", "thread exception rethrown at join")
try { thread_join(thread_spawn(fn() { let a = [1] return a[9] }, nil)) } catch e { caught = e }
ok(caught == "index out of range", "thread runtime error rethrown")
let t = thread_spawn(fn() { return 1 }, nil)
thread_join(t)
try { thread_join(t) caught = "" } catch e { caught = e }
ok(caught == "not a joinable thread", "second join refused")
ok(thread_with(lock, fn() { return 7 }) == 7, "thread_with")
try { thread_with(lock, fn() { throw "x" }) } catch e {}
ok(thread_with(lock, fn() { return 8 }) == 8, "thread_with releases on throw")

# more threads over time than the table holds at once
for i in 0..600 { thread_join(thread_spawn(fn(x) { return x }, i)) }
ok(true, "600 sequential threads")

# sleeping threads are not cut short by collector signals
let start = time_ms()
let sleeper = thread_spawn(fn() { thread_sleep_ms(400) return time_ms() }, nil)
churn(9)
ok(thread_join(sleeper) - start >= 400, "sleep lasts despite collections")

# starting processes while other threads allocate
let busy = thread_spawn(churn, 7)
ok(process_run("exit 3") == 3, "process from a threaded program")
ok(thread_join(busy) == 120, "busy thread unaffected")
print("ALL THREAD TESTS PASSED")
