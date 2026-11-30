import "test"
import "sqlite"
import "thread"
fn ok(v, name) { test_true(v, name) }
let file = tmp_path()
let db = sqlite_open(file)
ok(sqlite_script(db, "create table user(id integer primary key, name text, score real, note text); create table log(x)"), "script")
ok(sqlite_exec(db, "insert into user(name, score, note) values(?, ?, ?)", ["Ana", 9.5, nil]) == 1, "insert")
let evil = "Bo'); drop table user; --"
sqlite_exec(db, "insert into user(name, score) values(?, ?)", [evil, 3])
ok(sqlite_last_id(db) == 2, "last id")
let rows = sqlite_query(db, "select * from user order by id", [])
ok(len(rows) == 2 and rows[0].name == "Ana" and rows[0].score == 9.5 and rows[0].note == nil and rows[0].id == 1, "typed rows")
ok(rows[1].name == evil, "parameters are not run as SQL")
ok(sqlite_query(db, "select count(*) as n from user where score > ?", [5])[0].n == 1, "where")
ok(sqlite_exec(db, "update user set score = score + ?", [1]) == 2, "changed rows")
let errors = []
try { sqlite_query(db, "select * from nope", []) } catch e { push(errors, e) }
try { sqlite_query(db, "select ?", []) } catch e { push(errors, e) }
try { sqlite_query(db, "select 1; delete from user", []) } catch e { push(errors, e) }
ok(len(errors) == 3 and find(errors[0], "no such table") > 0, "errors are catchable")
ok(sqlite_close(db) == 0, "close")
let again = sqlite_open(file)
ok(len(sqlite_query(again, "select * from user", [])) == 2, "data persisted")
fn writer(n) {
    let c = sqlite_open(file)
    for i in 0..25 { sqlite_exec(c, "insert into log values(?)", [n]) }
    sqlite_close(c)
}
thread_map(writer, [1, 2, 3, 4])
ok(sqlite_query(again, "select count(*) as n from log", [])[0].n == 100, "four threads writing")
sqlite_close(again)
shell("rm -f " + file)
print("ALL SQLITE TESTS PASSED")
