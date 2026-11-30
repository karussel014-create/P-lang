class Animal {
    fn init(self, name) { self.name = name }
    fn speak(self) { return "..." }
    fn intro(self) { return self.name + " says " + self.speak() }
    fn tag(self, x) { return x + ":" + self.name }
}
class Dog extends Animal {
    fn speak(self) { return "woof" }
    fn tag(self, x) { return "dog " + super.tag(x) }
}
class Puppy extends Dog {
    fn init(self, name, age) { super.init(name) self.age = age }
    fn speak(self) { return "tiny " + super.speak() }
    fn later(self) { return fn() { return super.speak() } }
}
class Empty {}
class Child extends Empty { fn hi(self) { return "hi" } }
let a = Animal("Generic")
let d = Dog("Rex")
let p = Puppy("Bo", 1)
print(a.intro())
print(d.intro(), "/", d.tag("id"))
print(p.intro(), "/", p.tag("id"), p.age, type_of(p), p.__type)
print(p.later()(), Child().hi(), Empty().__type)
