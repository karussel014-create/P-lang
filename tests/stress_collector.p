fn work(i) { return {id: i, name: "item" + str(i), tags: [str(i), str(i * 2)]} }
let keep = []
let table = {}
for i in 0..300000 {
    let o = work(i)
    if i % 1000 == 0 { push(keep, o) table["k" + str(i)] = o.name }
}
let bad = 0
for j in 0..len(keep) {
    let o = keep[j]
    if o.id != j * 1000 or o.name != "item" + str(o.id) or o.tags[1] != str(o.id * 2) or table["k" + str(o.id)] != o.name { bad = bad + 1 }
}
print("kept", len(keep), "bad", bad)
