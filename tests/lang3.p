struct Point { x, y }
struct Empty {}
let p = Point(1, 2)
print(p.x + p.y, p.__type, type_of(p), len(Empty()))
p.x = 10
print(p.x)
fn adder(n) { return fn(x) { return x + n } }
let add5 = adder(5)
print(add5(1), adder(2)(3))
fn nest(a) {
    let b = 2
    return fn(c) { return fn(d) { return a + b + c + d } }
}
print(nest(1)(3)(4))
let scale = 3
fn apply(f, l) { let o = [] for v in l { push(o, f(v)) } return o }
print(join(apply(fn(v) { return v * scale }, [1, 2]), ","))
let counters = []
for i in 0..3 { push(counters, fn() { return i }) }
print(counters[0](), counters[2]())
fn risky(n) { if n > 2 { throw {code: n, why: "too big"} } return n }
fn guard(n) {
    let seen = "none"
    let tries = 0
    try {
        tries = tries + 1
        seen = "before"
        risky(n)
        return "fine " + str(n)
    } catch e {
        return "caught " + e.why + " " + str(e.code) + " " + seen + " " + str(tries)
    }
}
print(guard(1))
print(guard(7))
try { let l = [1] print(l[5]) } catch e { print("rt:", e) }
try { print(1 / 0) } catch e { print(e) }
try { try { throw "in" } catch a { throw a + "-out" } } catch b { print(b) }
for i in 0..5 {
    try {
        if i == 1 { continue }
        if i == 3 { break }
        print("i", i)
    } catch e { print("no") }
}
try { throw 1 } catch e { print("handlers balanced", e) }
let total = 0
try { total = 5 throw 0 } catch e { total = total + 1 }
print(total)
