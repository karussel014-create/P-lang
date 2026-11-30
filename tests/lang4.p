class Counter {
    fn init(self, start) { self.n = start self.log = [] }
    fn bump(self) { self.n = self.n + 1 push(self.log, self.n) return self }
    fn add(self, k) { self.n = self.n + k return self.n }
    fn twice(self) { self.bump() self.bump() return self.n }
}
class Plain { fn hi(me) { return "hi " + me.__type } }
let a = Counter(5)
let b = Counter(100)
a.bump().bump()
print(a.n, b.n, a.add(3), a.twice(), join(a.log, ","), type_of(a.bump), Plain().hi())
let m = a.add
print(m(1), a.n)
fn tally() {
    let n = 0
    let inc = fn() { n = n + 1 return n }
    let get = fn() { return n }
    inc()
    inc()
    n = n * 10
    inc()
    return get() + n
}
print(tally())
fn make() { let hits = 0 return fn() { hits = hits + 1 return hits } }
let x = make()
let y = make()
print(x(), x(), y(), x())
fn deep() { let v = 1 let f = fn() { let g = fn() { v = v + 1 } g() g() } f() return v }
print(deep())
fn params(p) { let f = fn() { p = p + "!" } f() return p }
print(params("hey"))
let fs = []
for i in 0..3 { push(fs, fn() { i = i + 10 return i }) }
print(fs[0](), fs[0](), fs[2]())
fn x_then(v) { let bump = fn() { v = v + 1 return v } return v + bump() + v }
print(x_then(1))
fn t() { let seen = 0 try { seen = 7 throw 1 } catch e { seen = seen + e } return seen }
print(t())
