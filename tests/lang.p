fn add(a, b) { return a + b }
fn side(l, x) { push(l, x) return x }
let order = []
print(add(side(order, 1), side(order, 2)), order[0], order[1])
let x = 5
if true { let x = x + 1 print(x) }
print(x, 7 / 2, 7 % 3, 7 / 2.0, -x, not x, "a" + 1, nil == nil, "ab" < "b")
let m = [[0, 0], [0, 0]]
m[1][0] = 9
print(m[1][0], len(m), substr("hello", 1, 4), find("hello", "ll"), ord("A"), chr(66))
let s = 0
for i in 0..10 { if i % 2 == 0 { continue } s = s + i }
print(s)
