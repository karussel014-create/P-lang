let u = {name: "Ana", "age": 30, tags: ["a"]}
u.age = u.age + 1
u["city"] = "Cebu"
print(u.name, u["age"], u.city, u.missing, len(u), has(u, "name"), type_of(u), type_of(2.5))
del(u, "city")
for k in u { print(k) }
let n = {a: {b: [0, {c: 1}]}}
n.a.b[1].c = 7
print(n.a.b[1].c, len(keys(n)), {}, [1] == [1])
fn double(x) { return x * 2 }
fn apply(f, x) { return f(x) }
let ops = {d: double}
let g = double
print(apply(double, 4), ops.d(5), g(6), type_of(g), g)
