/* P 0.10.1 bootstrap kernel: a tree-walking interpreter for core P.
 * It never emits C itself. Compiling is done by running src/compiler.p. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <setjmp.h>
#include <sys/wait.h>

/* ---------- values ---------- */
enum { NIL, INT, FLT, STR, LST, MAP, FUN };
typedef struct L L;
typedef struct { int t; long i; double f; char *s; long n; L *l; } V;
struct L { V *a, *k; long n, cap; };  /* maps: k[i] -> a[i] */

static void die(const char *m, const char *x) { fprintf(stderr, "p: %s %s\n", m, x ? x : ""); exit(1); }
static void *mem(size_t n) { void *p = calloc(1, n ? n : 1); if (!p) die("out of memory", 0); return p; }
static V vi(long i) { V v = {INT}; v.i = i; return v; }
static V vf(double f) { V v = {FLT}; v.f = f; return v; }
static V vnil(void) { V v = {NIL}; return v; }
static V vsn(const char *s, long n) { V v = {STR}; v.s = mem(n + 1); memcpy(v.s, s, n); v.n = n; return v; }
static V vs(const char *s) { return s ? vsn(s, strlen(s)) : vnil(); }
static V vl(void) { V v = {LST}; v.l = mem(sizeof(L)); return v; }
static V vm_(void) { V v = vl(); v.t = MAP; return v; }
static void push(L *l, V x) {
    if (l->n == l->cap) { l->cap = l->cap * 2 + 8; l->a = realloc(l->a, l->cap * sizeof(V)); if (!l->a) die("out of memory", 0); }
    l->a[l->n++] = x;
}
static long num(V v) { return v.t == FLT ? (long)v.f : v.t == STR ? atol(v.s) : v.i; }
static double dbl(V v) { return v.t == FLT ? v.f : v.t == STR ? atof(v.s) : (double)v.i; }
static int truth(V v) { return v.t == INT ? v.i != 0 : v.t == FLT ? v.f != 0 : v.t == STR ? v.n > 0 : v.t == LST || v.t == MAP ? v.l->n > 0 : v.t == FUN; }
static V tostr(V v) {
    char b[64];
    if (v.t == STR) return v;
    if (v.t == NIL) return vs("nil");
    if (v.t == INT) snprintf(b, 64, "%ld", v.i); else if (v.t == FLT) snprintf(b, 64, "%.15g", v.f);
    else if (v.t == FUN) strcpy(b, "<fn>"); else snprintf(b, 64, "<%s %ld>", v.t == MAP ? "map" : "list", v.l->n);
    return vs(b);
}
static V cat(V a, V b) {
    a = tostr(a); b = tostr(b);
    V r = {STR}; r.n = a.n + b.n; r.s = mem(r.n + 1); memcpy(r.s, a.s, a.n); memcpy(r.s + a.n, b.s, b.n);
    return r;
}

static long mfind(L *m, V key) { V k = tostr(key); for (long i = 0; i < m->n; i++) if (!strcmp(m->k[i].s, k.s)) return i; return -1; }
static void mset(L *m, V key, V x) {
    long i = mfind(m, key);
    if (i >= 0) { m->a[i] = x; return; }
    if (m->n == m->cap) { m->cap = m->cap * 2 + 8; m->a = realloc(m->a, m->cap * sizeof(V)); m->k = realloc(m->k, m->cap * sizeof(V)); if (!m->a || !m->k) die("out of memory", 0); }
    m->k[m->n] = tostr(key); m->a[m->n++] = x;
}

/* ---------- lexer ---------- */
enum { T_ID, T_NUM, T_STR, T_OP, T_EOF };
typedef struct { int k, line; char *s; } Tok;
static Tok *tk; static int ntk, captk, pos;
static void add(int k, const char *s, long n, int line) {
    if (ntk == captk) { captk = captk * 2 + 256; tk = realloc(tk, captk * sizeof(Tok)); }
    tk[ntk].k = k; tk[ntk].line = line; tk[ntk++].s = strndup(s, n);
}
#define ISAL(c) (((c) >= 'a' && (c) <= 'z') || ((c) >= 'A' && (c) <= 'Z') || (c) == '_')
#define ISDG(c) ((c) >= '0' && (c) <= '9')
static void lex(const char *p) {
    int line = 1;
    while (*p) {
        const char *s = p;
        if (*p == '\n') { line++; p++; }
        else if (strchr(" \t\r", *p)) p++;
        else if (*p == '#' || (*p == '/' && p[1] == '/')) while (*p && *p != '\n') p++;
        else if (ISAL(*p)) { while (ISAL(*p) || ISDG(*p)) p++; add(T_ID, s, p - s, line); }
        else if (ISDG(*p)) {
            while (ISDG(*p)) p++;
            if (*p == '.' && ISDG(p[1])) { p++; while (ISDG(*p)) p++; }
            add(T_NUM, s, p - s, line);
        } else if (*p == '"') {
            char *b = mem(strlen(p)); long n = 0; p++;
            while (*p && *p != '"') {
                if (*p == '\\' && p[1]) { p++; b[n++] = *p == 'n' ? '\n' : *p == 't' ? '\t' : *p == 'r' ? '\r' : *p == 'e' ? 27 : *p; p++; }
                else b[n++] = *p++;
            }
            if (!*p) die("unterminated string", 0);
            p++; add(T_STR, b, n, line);
        } else if (*p == '`') {
            s = ++p; while (*p && *p != '`') { if (*p == '\n') line++; p++; }
            if (!*p) die("unterminated raw string", 0);
            add(T_STR, s, p - s, line); p++;
        } else {
            int n = (strchr("=!<>", *p) && p[1] == '=') || (*p == '.' && p[1] == '.') ? 2 : 1;
            add(T_OP, p, n, line); p += n;
        }
    }
    add(T_EOF, "", 0, line);
}

/* ---------- parser ---------- */
enum { N_LIT, N_VAR, N_LIST, N_MAP, N_CALLV, N_LAMBDA, N_TRY, N_THROW, N_CALL, N_INDEX, N_UN, N_BIN, N_LET, N_SET, N_IF, N_WHILE, N_FOR, N_RET, N_BRK, N_CNT, N_BLOCK, N_EXPR };
typedef struct N N;
struct N { int k, n, cap, line; char *s; V v; N **c; };
typedef struct { char *name, *self, *key; int np, nm, *m, up; char **p; N *body; } Fn;  /* body == 0: struct or class (m = methods) */
static int by_ref;  /* set when closures or classes exist: locals then live in boxes */
static Fn fns[512]; static int nfn;

static N *node(int k, const char *s) { N *n = mem(sizeof(N)); n->k = k; n->s = s ? strdup(s) : 0; n->line = tk[pos].line; return n; }
static void kid(N *n, N *c) { if (n->n == n->cap) { n->cap = n->cap * 2 + 4; n->c = realloc(n->c, n->cap * sizeof(N *)); } n->c[n->n++] = c; }
static void perr(const char *m) { fprintf(stderr, "p: line %d: %s near '%s'\n", tk[pos].line, m, tk[pos].s); exit(1); }
static int is(const char *s) { return (tk[pos].k == T_OP || tk[pos].k == T_ID) && !strcmp(tk[pos].s, s); }
static int eat(const char *s) { if (is(s)) { pos++; return 1; } return 0; }
static void need(const char *s) { if (!eat(s)) { fprintf(stderr, "p: expected '%s'\n", s); perr("syntax error"); } }
static char *ident(void) { if (tk[pos].k != T_ID) perr("expected name"); return tk[pos++].s; }
static N *expr(void);
static N *block(void);

static void args_until(N *n, const char *end) { while (!eat(end)) { kid(n, expr()); if (!eat(",")) { need(end); break; } } }
static void params(Fn *f, const char *end) {
    f->p = mem(32 * sizeof(char *));
    while (!eat(end)) { if (f->np == 32) perr("too many params"); f->p[f->np++] = ident(); eat(","); }
}
static int new_fn(char *name) {
    if (nfn == 512) die("too many functions", 0);
    fns[nfn].name = name; return nfn++;
}
static N *primary(void) {
    N *n; Tok t = tk[pos];
    if (t.k == T_NUM) { n = node(N_LIT, 0); n->v = strchr(t.s, '.') ? vf(atof(t.s)) : vi(atol(t.s)); pos++; return n; }
    if (t.k == T_STR) { n = node(N_LIT, 0); n->v = vs(t.s); pos++; return n; }
    if (eat("(")) { n = expr(); need(")"); return n; }
    if (eat("[")) { n = node(N_LIST, 0); args_until(n, "]"); return n; }
    if (eat("{")) {
        n = node(N_MAP, 0);
        while (!eat("}")) {
            if (tk[pos].k != T_ID && tk[pos].k != T_STR) perr("expected map key");
            N *k = node(N_LIT, 0); k->v = vs(tk[pos++].s); need(":"); kid(n, k); kid(n, expr());
            if (!eat(",")) { need("}"); break; }
        }
        return n;
    }
    if (is("true") || is("false")) { n = node(N_LIT, 0); n->v = vi(is("true")); pos++; return n; }
    if (eat("nil")) { n = node(N_LIT, 0); n->v = vnil(); return n; }
    if (eat("fn")) {
        n = node(N_LAMBDA, 0); int i = new_fn(""); n->v = vi(i); by_ref = 1;
        need("("); params(&fns[i], ")"); fns[i].body = block();
        return n;
    }
    char *name = ident();
    if (is("(") && tk[pos].line == tk[pos - 1].line) { pos++; n = node(N_CALL, name); args_until(n, ")"); return n; }
    return node(N_VAR, name);
}
static N *postfix(void) {
    N *n = primary();
    for (;;) {
        N *x;
        if (is(".")) { pos++; x = node(N_INDEX, 0); kid(x, n); N *k = node(N_LIT, 0); k->v = vs(ident()); kid(x, k); }
        else if (is("[") && tk[pos].line == tk[pos - 1].line) { pos++; x = node(N_INDEX, 0); kid(x, n); kid(x, expr()); need("]"); }
        else if (is("(") && tk[pos].line == tk[pos - 1].line) { pos++; x = node(N_CALLV, 0); kid(x, n); args_until(x, ")"); }
        else break;
        n = x;
    }
    return n;
}
static N *unary(void) {
    if (is("-") || is("not")) { N *n = node(N_UN, tk[pos++].s); kid(n, unary()); return n; }
    return postfix();
}
static const char *OPS[] = { " or ", " and ", " == != < <= > >= ", " + - ", " * / % " };
static N *binary(int lv) {
    if (lv == 5) return unary();
    N *a = binary(lv + 1);
    for (;;) {
        char pat[32];
        if (tk[pos].k != T_OP && tk[pos].k != T_ID) return a;
        snprintf(pat, 32, " %s ", tk[pos].s);
        if (!strstr(OPS[lv], pat)) return a;
        N *n = node(N_BIN, tk[pos++].s); kid(n, a); kid(n, binary(lv + 1)); a = n;
    }
}
static N *expr(void) { return binary(0); }
static N *stmt(void) {
    N *n;
    if (eat("let")) { n = node(N_LET, ident()); need("="); kid(n, expr()); }
    else if (eat("if")) {
        n = node(N_IF, 0); kid(n, expr()); kid(n, block());
        if (eat("else")) kid(n, is("if") ? stmt() : block());
    } else if (eat("while")) { n = node(N_WHILE, 0); kid(n, expr()); kid(n, block()); }
    else if (eat("for")) {
        n = node(N_FOR, ident()); need("in"); kid(n, expr());
        if (eat("..")) kid(n, expr());
        kid(n, block());
    } else if (eat("return")) { n = node(N_RET, 0); if (!is("}") && !is(";")) kid(n, expr()); }
    else if (eat("throw")) { n = node(N_THROW, 0); kid(n, expr()); }
    else if (eat("try")) { n = node(N_TRY, 0); kid(n, block()); need("catch"); n->s = ident(); kid(n, block()); }
    else if (eat("break")) n = node(N_BRK, 0);
    else if (eat("continue")) n = node(N_CNT, 0);
    else {
        N *e = expr();
        if (eat("=")) {
            if (e->k != N_VAR && e->k != N_INDEX) perr("bad assignment");
            n = node(N_SET, 0); kid(n, e); kid(n, expr());
        } else { n = node(N_EXPR, 0); kid(n, e); }
    }
    eat(";");
    return n;
}
static N *block(void) { N *n = node(N_BLOCK, 0); need("{"); while (!eat("}")) kid(n, stmt()); return n; }
static void class_decl(void) {
    int c = new_fn(ident()); by_ref = 1;
    if (eat("extends")) {
        char *s = ident(); int p = 0; while (p < c && strcmp(fns[p].name, s)) p++;
        if (p == c || !fns[p].m) perr("unknown parent class");
        fns[c].up = p + 1; fns[c].np = fns[p].np;
    }
    need("{"); fns[c].m = mem(64 * sizeof(int));
    while (!eat("}")) {
        need("fn"); int i = new_fn(""); fns[i].key = ident(); need("("); fns[i].self = ident(); eat(",");
        params(&fns[i], ")"); fns[i].body = block();
        if (fns[c].nm == 64) perr("too many methods");
        fns[c].m[fns[c].nm++] = i;
        if (!strcmp(fns[i].key, "init")) fns[c].np = fns[i].np;
    }
}
static N *program(void) {
    N *top = node(N_BLOCK, 0);
    while (tk[pos].k != T_EOF) {
        if (eat("fn") && tk[pos].k == T_ID) {
            int i = new_fn(ident()); need("("); params(&fns[i], ")"); fns[i].body = block();
        } else if (eat("class")) class_decl();
        else if (eat("struct")) {
            int i = new_fn(ident()); need("{"); params(&fns[i], "}");
        } else { if (pos && is("(") && !strcmp(tk[pos - 1].s, "fn")) pos--; kid(top, stmt()); }
    }
    return top;
}

/* ---------- interpreter ---------- */
typedef struct { char *name; V *p, v; } Var;
static Var loc[65536], glob[4096]; static int nloc, nglob, base, depth;
static V argl, retv; static int curline;
enum { X_OK_, X_RET, X_BRK, X_CNT };
static int exec(N *n);
static V eval(N *n);

static jmp_buf *handler; static V thrown;
static void raise_(V v) {
    if (handler) { thrown = v; longjmp(*handler, 1); }
    fflush(stdout); fprintf(stderr, "p: uncaught error near line %d: %s\n", curline, tostr(v).s); exit(1);
}
static void rt(const char *m, const char *x) {
    if (handler) raise_(x ? cat(cat(vs(m), vs(" ")), vs(x)) : vs(m));
    fprintf(stderr, "p: runtime error near line %d: %s %s\n", curline, m, x ? x : ""); exit(1);
}
static V *try_look(const char *s) {
    for (int i = nloc - 1; i >= base; i--) if (!strcmp(loc[i].name, s)) return loc[i].p;
    for (int i = nglob - 1; i >= 0; i--) if (!strcmp(glob[i].name, s)) return glob[i].p;
    return 0;
}
static V *look(const char *s) {
    V *v = try_look(s); if (!v) rt("undefined variable", s); return v;
}
static int fn_index(const char *s) { for (int i = 0; i < nfn; i++) if (!strcmp(fns[i].name, s)) return i; return -1; 
}
static V *box(V v) { V *p = mem(sizeof(V)); *p = v; return p; }
static void bind_to(char *name, V v, V *ref) {
    if (nloc == 65536) rt("stack overflow", 0);
    loc[nloc].name = name; loc[nloc].v = v; loc[nloc].p = ref ? ref : &loc[nloc].v; nloc++;
}
static void bind(char *name, V v) { bind_to(name, v, by_ref ? box(v) : 0); }
static int status(int s) { return s < 0 ? 1 : WIFEXITED(s) ? WEXITSTATUS(s) : 128; }
static V builtin(const char *f, V *a, int n) {
#define B(name, argc) else if (!strcmp(f, name) && n == argc)
    if (!strcmp(f, "print")) { for (int i = 0; i < n; i++) printf("%s%s", i ? " " : "", tostr(a[i]).s); puts(""); fflush(stdout); return vnil(); }
    B("len", 1) return vi(a[0].t == LST || a[0].t == MAP ? a[0].l->n : a[0].n);
    B("keys", 1) { V l = vl(); if (a[0].t == MAP) for (long i = 0; i < a[0].l->n; i++) push(l.l, a[0].l->k[i]); return l; }
    B("has", 2) return vi(a[0].t == MAP && mfind(a[0].l, a[1]) >= 0);
    B("del", 2) {
        long i = a[0].t == MAP ? mfind(a[0].l, a[1]) : -1; if (i < 0) return vi(0);
        L *m = a[0].l; m->n--; memmove(m->a + i, m->a + i + 1, (m->n - i) * sizeof(V)); memmove(m->k + i, m->k + i + 1, (m->n - i) * sizeof(V)); return vi(1);
    }
    B("type_of", 1) { const char *t[] = { "nil", "int", "float", "string", "list", "map", "function" }; return vs(t[a[0].t]); }
    B("push", 2) { if (a[0].t != LST) rt("push needs a list", 0); push(a[0].l, a[1]); return vnil(); }
    B("pop", 1) return a[0].t == LST && a[0].l->n ? a[0].l->a[--a[0].l->n] : vnil();
    B("join", 2) {
        if (a[0].t != LST) rt("join needs a list", 0);
        long total = 0, at = 0, m = a[0].l->n; V sep = tostr(a[1]), *s = mem(m * sizeof(V));
        for (long i = 0; i < m; i++) { s[i] = tostr(a[0].l->a[i]); total += s[i].n + (i ? sep.n : 0); }
        V r = {STR}; r.n = total; r.s = mem(total + 1);
        for (long i = 0; i < m; i++) { if (i) { memcpy(r.s + at, sep.s, sep.n); at += sep.n; } memcpy(r.s + at, s[i].s, s[i].n); at += s[i].n; }
        return r;
    }
    B("substr", 3) { long s = num(a[1]), e = num(a[2]); if (s < 0) s = 0; if (e > a[0].n) e = a[0].n; return e > s ? vsn(a[0].s + s, e - s) : vs(""); }
    B("find", 2) { char *p = strstr(tostr(a[0]).s, tostr(a[1]).s); return vi(p ? p - a[0].s : -1); }
    B("str", 1) return tostr(a[0]);
    B("int", 1) return vi(num(a[0]));
    B("float", 1) return vf(dbl(a[0]));
    B("ord", 1) return vi(a[0].t == STR ? (unsigned char)a[0].s[0] : 0);
    B("chr", 1) { char c = (char)num(a[0]); return vsn(&c, 1); }
    B("read_file", 1) {
        FILE *h = fopen(tostr(a[0]).s, "rb"); if (!h) return vnil();
        size_t cap = 4096, len = 0, got; char *b = mem(cap);
        while ((got = fread(b + len, 1, cap - len, h)) > 0) { len += got; if (len == cap) b = realloc(b, cap *= 2); }
        fclose(h); return vsn(b, len);
    }
    B("write_file", 2) { FILE *h = fopen(tostr(a[0]).s, "wb"); if (!h) return vi(0); V s = tostr(a[1]); int ok = fwrite(s.s, 1, s.n, h) == (size_t)s.n; return vi(!fclose(h) && ok); }
    B("pipe_write", 2) { FILE *h = popen(tostr(a[0]).s, "w"); if (!h) return vi(1); V s = tostr(a[1]); fwrite(s.s, 1, s.n, h); return vi(status(pclose(h))); }
    B("shell", 1) { fflush(stdout); return vi(status(system(tostr(a[0]).s))); }
    B("args", 0) return argl;
    B("env", 1) return vs(getenv(tostr(a[0]).s));
    B("tmp_path", 0) { char t[] = "/tmp/p_XXXXXX"; int fd = mkstemp(t); if (fd < 0) rt("mkstemp failed", 0); close(fd); return vs(t); }
    B("exit", 1) exit((int)num(a[0]));
    rt("unknown function or wrong argument count:", f); return vnil();
}
static V invoke(int i, V *a, int n, L *env);
static void methods(int c, V m, V *self) {
    V sup = vm_();
    if (fns[c].up) { methods(fns[c].up - 1, m, self); for (long i = 0; i < m.l->n; i++) mset(sup.l, m.l->k[i], m.l->a[i]); }
    for (int j = 0; j < fns[c].nm; j++) {
        Fn *f = &fns[fns[c].m[j]];
        V method = {FUN}, env = vm_(); method.i = fns[c].m[j]; method.l = env.l;
        mset(env.l, vs(f->self), vi((long)self));
        if (fns[c].up) mset(env.l, vs("super"), vi((long)box(sup)));
        mset(m.l, vs(f->key), method);
    }
}
static V construct(int c, V *a, int n) {
    V m = vm_(); mset(m.l, vs("__type"), vs(fns[c].name));
    for (int j = 0; !fns[c].m && j < n; j++) mset(m.l, vs(fns[c].p[j]), a[j]);
    if (fns[c].m) methods(c, m, box(m));
    long i = fns[c].m ? mfind(m.l, vs("init")) : -1;
    if (i >= 0) invoke((int)m.l->a[i].i, a, n, m.l->a[i].l);
    return m;
}
static V invoke(int i, V *a, int n, L *env) {
    if (fns[i].np != n) rt("wrong argument count for", fns[i].name);
    if (!fns[i].body) return construct(i, a, n);
    if (++depth > 5000) rt("recursion too deep", fns[i].name);
    int ob = base, on = nloc; base = nloc;
    for (long j = 0; env && j < env->n; j++) bind_to(env->k[j].s, vnil(), (V *)env->a[j].i);
    for (int j = 0; j < n; j++) bind(fns[i].p[j], a[j]);
    retv = vnil(); exec(fns[i].body);
    V r = retv; retv = vnil(); nloc = on; base = ob; depth--;
    return r;
}
static V call(N *n) {
    int skip = n->k == N_CALLV, argc = n->n - skip;
    V a[64], f = skip ? eval(n->c[0]) : vnil(); if (argc > 64) rt("too many arguments", n->s);
    if (!skip) { V *v = try_look(n->s); if (v) f = *v, skip = -1; }
    for (int i = 0; i < argc; i++) a[i] = eval(n->c[i + (skip > 0)]);
    if (skip) { if (f.t != FUN) rt("not a function", n->s); return invoke((int)f.i, a, argc, f.l); }
    int i = fn_index(n->s);
    return i >= 0 ? invoke(i, a, argc, 0) : builtin(n->s, a, argc);
}
static V index_of(V a, V x) {
    if (a.t == MAP) { long j = mfind(a.l, x); return j < 0 ? vnil() : a.l->a[j]; }
    long i = num(x);
    if (a.t == STR) return i >= 0 && i < a.n ? vsn(a.s + i, 1) : vs("");
    if (a.t != LST || i < 0 || i >= a.l->n) rt("index out of range", 0);
    return a.l->a[i];
}
static V binop(const char *o, V a, V b) {
    int fl = a.t == FLT || b.t == FLT;
    if (!strcmp(o, "==") || !strcmp(o, "!=")) {
        int eq = a.t == STR || b.t == STR ? a.t == b.t && a.n == b.n && !memcmp(a.s, b.s, a.n)
               : a.t >= LST || b.t >= LST ? a.t == b.t && a.l == b.l && a.i == b.i : a.t == NIL || b.t == NIL ? a.t == b.t : dbl(a) == dbl(b);
        return vi(*o == '=' ? eq : !eq);
    }
    if (*o == '<' || *o == '>') {
        double c = a.t == STR && b.t == STR ? strcmp(a.s, b.s) : fl ? dbl(a) - dbl(b) : (num(a) > num(b)) - (num(a) < num(b));
        return vi(*o == '<' ? (o[1] ? c <= 0 : c < 0) : (o[1] ? c >= 0 : c > 0));
    }
    if (*o == '+') return a.t == STR || b.t == STR ? cat(a, b) : fl ? vf(dbl(a) + dbl(b)) : vi(num(a) + num(b));
    if (*o == '-') return fl ? vf(dbl(a) - dbl(b)) : vi(num(a) - num(b));
    if (*o == '*') return fl ? vf(dbl(a) * dbl(b)) : vi(num(a) * num(b));
    if (fl && *o == '/') return vf(dbl(a) / dbl(b));
    if (!num(b)) rt("division by zero", 0);
    return vi(*o == '/' ? num(a) / num(b) : num(a) % num(b));
}
static V eval(N *n) {
    curline = n->line;
    switch (n->k) {
    case N_LIT: return n->v;
    case N_VAR: { V *v = try_look(n->s); if (v) return *v; int i = fn_index(n->s); if (i < 0) rt("undefined variable", n->s); V f = {FUN}; f.i = i; return f; }
    case N_MAP: { V m = vm_(); for (int i = 0; i < n->n; i += 2) mset(m.l, n->c[i]->v, eval(n->c[i + 1])); return m; }
    case N_CALLV: return call(n);
    case N_LAMBDA: {  /* closures share the enclosing variables */
        V f = {FUN}, env = vm_(); f.i = n->v.i;
        for (int i = base; i < nloc; i++) mset(env.l, vs(loc[i].name), vi((long)loc[i].p));
        f.l = env.l; return f;
    }
    case N_LIST: { V l = vl(); for (int i = 0; i < n->n; i++) push(l.l, eval(n->c[i])); return l; }
    case N_CALL: return call(n);
    case N_INDEX: { V a = eval(n->c[0]), x = eval(n->c[1]); return index_of(a, x); }
    case N_UN: { V a = eval(n->c[0]); return *n->s == '-' ? (a.t == FLT ? vf(-a.f) : vi(-num(a))) : vi(!truth(a)); }
    default: break;
    }
    if (!strcmp(n->s, "and")) return vi(truth(eval(n->c[0])) && truth(eval(n->c[1])));
    if (!strcmp(n->s, "or")) return vi(truth(eval(n->c[0])) || truth(eval(n->c[1])));
    V a = eval(n->c[0]), b = eval(n->c[1]);
    return binop(n->s, a, b);
}
static int exec(N *n) {
    curline = n->line;
    switch (n->k) {
    case N_BLOCK: { int mark = nloc; depth++; for (int i = 0, f; i < n->n; i++) if ((f = exec(n->c[i]))) { nloc = mark; depth--; return f; } nloc = mark; depth--; return X_OK_; }
    case N_LET: bind(n->s, eval(n->c[0])); break;
    case N_SET: {
        N *t = n->c[0]; V v = eval(n->c[1]);
        if (t->k == N_VAR) *look(t->s) = v;
        else {
            V a = eval(t->c[0]), x = eval(t->c[1]);
            if (a.t == MAP) mset(a.l, x, v);
            else { long i = num(x); if (a.t != LST || i < 0 || i >= a.l->n) rt("index out of range", 0); a.l->a[i] = v; }
        }
        break;
    }
    case N_IF: if (truth(eval(n->c[0]))) return exec(n->c[1]); if (n->n > 2) return exec(n->c[2]); break;
    case N_WHILE: while (truth(eval(n->c[0]))) { int f = exec(n->c[1]); if (f == X_BRK) break; if (f == X_RET) return f; } break;
    case N_FOR: {
        V a = eval(n->c[0]); int range = n->n == 3; long i = range ? num(a) : 0, end = range ? num(eval(n->c[1])) : 0;
        if (!range && a.t != LST && a.t != MAP) rt("for needs a list or map", 0);
        for (; range ? i < end : i < a.l->n; i++) {
            bind(n->s, range ? vi(i) : a.t == MAP ? a.l->k[i] : a.l->a[i]); int f = exec(n->c[n->n - 1]); nloc--;
            if (f == X_BRK) break;
            if (f == X_RET) return f;
        }
        break;
    }
    case N_THROW: raise_(eval(n->c[0])); break;
    case N_TRY: {
        jmp_buf jb, *old = handler; int on = nloc, ob = base, od = depth;
        handler = &jb;
        if (!setjmp(jb)) { int f = exec(n->c[0]); handler = old; return f; }
        handler = old; nloc = on; base = ob; depth = od;
        bind(n->s, thrown); int f = exec(n->c[1]); nloc--;
        return f;
    }
    case N_RET: retv = n->n ? eval(n->c[0]) : vnil(); return X_RET;
    case N_BRK: return X_BRK;
    case N_CNT: return X_CNT;
    default: eval(n->c[0]);
    }
    return X_OK_;
}

/* ---------- driver ---------- */
static char *slurp(const char *path) {
    V v = vs(path), r = builtin("read_file", &v, 1);
    if (r.t == NIL) die("cannot read", path);
    return r.s;
}
static int needs_c(void) {
    for (int i = 0; i < ntk; i++) if (tk[i].k == T_ID) {
        const char *w[] = { "c_include", "c_call", "c_do", "c_const", "c_code", "c_link", "import" };
        for (int j = 0; j < 7; j++) if (!strcmp(tk[i].s, w[j])) return 1;
    }
    return 0;
}
static const char *find_compiler(void) {
    static char buf[4200]; char exe[4096]; const char *e = getenv("P_COMPILER");
    if (e) return e;
    ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
    if (n > 0) { exe[n] = 0; *strrchr(exe, '/') = 0; snprintf(buf, sizeof buf, "%s/src/compiler.p", exe); if (!access(buf, R_OK)) return buf; }
    if (!access("/usr/lib/p-lang/src/compiler.p", R_OK)) return "/usr/lib/p-lang/src/compiler.p";
    die("cannot find compiler.p (set P_COMPILER)", 0); return 0;
}
static int interpret(void) {
    N *top = program();
    for (int i = 0; i < top->n; i++) {
        N *s = top->c[i];
        if (s->k == N_LET) { V v = eval(s->c[0]); if (nglob == 4096) die("too many globals", 0); glob[nglob].name = s->s; glob[nglob].v = v; glob[nglob].p = &glob[nglob].v; nglob++; }
        else exec(s);
    }
    for (int i = 0; i < nfn; i++) if (!strcmp(fns[i].name, "main")) { N *c = node(N_CALL, "main"); call(c); break; }
    return 0;
}
int main(int argc, char **argv) {
    if (argc < 2) die("usage: p run file.p | p compile file.p [-o out] | p file.p -- args", 0);
    int compile = !strcmp(argv[1], "compile"), run = !strcmp(argv[1], "run"), at = compile || run ? 2 : 1;
    if (at >= argc) die("missing input file", 0);
    const char *file = argv[at]; int rest = at + 1;
    argl = vl();
    if (!compile) {
        lex(slurp(file));
        if (!needs_c()) {
            if (rest < argc && !strcmp(argv[rest], "--")) rest++;
            for (int i = rest; i < argc; i++) push(argl.l, vs(argv[i]));
            return interpret();
        }
        ntk = 0;
    }
    push(argl.l, vs(compile ? "compile" : "run"));
    for (int i = at; i < argc; i++) push(argl.l, vs(argv[i]));
    lex(slurp(find_compiler()));
    return interpret();
}
