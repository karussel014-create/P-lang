# P 0.10.1 compiler, written in P. Translates P to C and builds it with gcc.
# Evaluation is left to right, both interpreted and compiled.

let RUNTIME = `#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <setjmp.h>
#include <pthread.h>
#include <semaphore.h>
#include <signal.h>
#include <errno.h>
#include <unistd.h>
#include <sys/wait.h>
enum { NIL, INT, FLT, STR, LST, MAP, FUN };
typedef struct L L;
typedef struct { int t; long i; double f; char *s; long n; L *l; } V;
struct L { V *a, *k; long n, cap; long *ix; long nix; };  /* maps: k[i] -> a[i], ix is a hash index */
static __thread const char *p_where = "?";
static __thread int p_depth;
typedef struct Try { jmp_buf jb; struct Try *prev; int depth; const char *where; V thrown; } Try;
static __thread Try *rt_top;
static void rt_push(Try *t) { t->prev = rt_top; t->depth = p_depth; t->where = p_where; rt_top = t; }
static void rt_pop(Try *t) { if (rt_top == t) rt_top = t->prev; }  /* also runs on return, break and continue */
static void rt(const char *m);
static void rt_leave(const char **s) { p_where = *s; p_depth--; }
#define P_FN const char *p_save __attribute__((cleanup(rt_leave))) = p_where; if (++p_depth > 20000) rt("recursion too deep");

/* ---------- conservative mark and sweep collector ---------- */
typedef struct { char *p; size_t n; char mark, atomic; } Blk;
static Blk *gb;
static size_t gn, gcap, gsince, glimit = 8u << 20, *gstk, gsn, gscap;
static char *gmin, *gmax;
#define P_THREADS 256
typedef struct { pthread_t id; char *top, *volatile sp; int used, running, failed; long serial; V fn, arg, result; } Th;
static Th th[P_THREADS];  /* in bss, so everything it holds is a root */
static __thread Th *me;
static pthread_mutex_t gc_mu = PTHREAD_MUTEX_INITIALIZER;
static sem_t gc_ack;
static volatile sig_atomic_t gc_epoch;
#define SIG_STOP (SIGRTMIN + 5)
#define SIG_GO (SIGRTMIN + 6)
static void gc_go(int s) { (void)s; }
static void gc_stop(int s) {
  (void)s; int saved = errno; volatile char here = 0;
  sig_atomic_t epoch = gc_epoch; me->sp = (char *)&here;  /* the signal frame above holds the registers */
  sigset_t wait; sigfillset(&wait); sigdelset(&wait, SIG_GO); sigdelset(&wait, SIGINT); sigdelset(&wait, SIGTERM);
  sem_post(&gc_ack);
  while (gc_epoch == epoch) sigsuspend(&wait);
  sem_post(&gc_ack);
  errno = saved;
}
static void gc_wait_ack(void) { while (sem_wait(&gc_ack) && errno == EINTR) {} }
static int gstress = -1;
extern char __data_start[], _end[];
static int gcmp(const void *a, const void *b) { const char *x = ((const Blk *)a)->p, *y = ((const Blk *)b)->p; return x < y ? -1 : x > y; }
static __attribute__((no_sanitize_address)) void gscan(const char *lo, const char *hi) {
  for (const char *q = (const char *)(((uintptr_t)lo + 7) & ~(uintptr_t)7); q + 8 <= hi; q += 8) {
    char *w = *(char *const *)q;
    if (w < gmin || w >= gmax) continue;
    size_t a = 0, b = gn;
    while (a < b) { size_t m = (a + b) / 2; if (gb[m].p <= w) a = m + 1; else b = m; }
    if (!a || w >= gb[a - 1].p + gb[a - 1].n || gb[a - 1].mark) continue;
    gb[a - 1].mark = 1;
    if (gb[a - 1].atomic) continue;
    if (gsn == gscap) { gscap = gscap * 2 + 1024; gstk = realloc(gstk, gscap * sizeof *gstk); if (!gstk) rt("out of memory"); }
    gstk[gsn++] = a - 1;
  }
}
static __attribute__((noinline)) void gstack(void) { volatile char here = 0; gscan((const char *)&here, me->top); }
static __attribute__((noinline)) void rt_collect(void) {  /* caller holds gc_mu */
  if (!gn || !me) return;
  jmp_buf regs; setjmp(regs); __builtin_unwind_init();
  /* nothing between stop and go may call malloc: a stopped thread may hold its lock */
  if (gscap < gn) { gscap = gn * 2; free(gstk); gstk = malloc(gscap * sizeof *gstk); if (!gstk) { fputs("p: out of memory\n", stderr); exit(1); } }
  qsort(gb, gn, sizeof *gb, gcmp);
  gmin = gb[0].p; gmax = gb[gn - 1].p + gb[gn - 1].n;
  int stopped = 0;
  for (int i = 0; i < P_THREADS; i++) if (&th[i] != me && th[i].running && !pthread_kill(th[i].id, SIG_STOP)) stopped++;
  for (int i = 0; i < stopped; i++) gc_wait_ack();
  gscan(__data_start, _end);
  gstack();
  for (int i = 0; i < P_THREADS; i++) if (&th[i] != me && th[i].running) gscan(th[i].sp, th[i].top);
  while (gsn) { size_t i = gstk[--gsn]; gscan(gb[i].p, gb[i].p + gb[i].n); }
  gc_epoch++;
  for (int i = 0; i < P_THREADS; i++) if (&th[i] != me && th[i].running) pthread_kill(th[i].id, SIG_GO);
  for (int i = 0; i < stopped; i++) gc_wait_ack();
  size_t keep = 0, live = 0;
  for (size_t i = 0; i < gn; i++) {
    if (gb[i].mark) { gb[i].mark = 0; live += gb[i].n + 64; gb[keep++] = gb[i]; }
    else free(gb[i].p);
  }
  gn = keep; gsince = 0; glimit = live * 2 > (8u << 20) ? live * 2 : (8u << 20);
}
static void *galloc(size_t n, int atomic) {
  if (!n) n = 1;
  pthread_mutex_lock(&gc_mu);
  if (gstress < 0) gstress = getenv("P_GC_STRESS") != 0;
  if (gsince > glimit || (gstress && gsince > 20000)) rt_collect();
  char *p = calloc(1, n);
  if (!p) { rt_collect(); p = calloc(1, n); if (!p) { fputs("p: out of memory\n", stderr); exit(1); } }
  if (gn == gcap) { gcap = gcap * 2 + 1024; gb = realloc(gb, gcap * sizeof *gb); if (!gb) { fputs("p: out of memory\n", stderr); exit(1); } }
  gb[gn].p = p; gb[gn].n = n; gb[gn].mark = 0; gb[gn++].atomic = atomic;
  gsince += n + 64;
  pthread_mutex_unlock(&gc_mu);
  return p;
}
static void *mem(size_t n) { return galloc(n, 0); }
static void *mema(size_t n) { return galloc(n, 1); }

/* ---------- values ---------- */
static V p_i(long i) { V v = {INT}; v.i = i; return v; }
static V p_f(double f) { V v = {FLT}; v.f = f; return v; }
static V p_nil(void) { V v = {NIL}; return v; }
static V p_sn(const char *s, long n) { V v = {STR}; v.s = mema(n + 1); memcpy(v.s, s, n); v.n = n; return v; }
static V p_s(const char *s) { return s ? p_sn(s, strlen(s)) : p_nil(); }
static V p_take(char *s) { V v = p_s(s); free(s); return v; }
static V p_vp(const void *p) { return p ? p_i((long)p) : p_nil(); }
static V p_same(V v) { return v; }
#define P_BOX(...) _Generic((__VA_ARGS__), V: p_same, float: p_f, double: p_f, long double: p_f, char *: p_s, const char *: p_s, \
  _Bool: p_i, char: p_i, signed char: p_i, unsigned char: p_i, short: p_i, unsigned short: p_i, int: p_i, unsigned: p_i, \
  long: p_i, unsigned long: p_i, long long: p_i, unsigned long long: p_i, default: p_vp)(__VA_ARGS__)
static long p_int(V v) { return v.t == FLT ? (long)v.f : v.t == STR ? atol(v.s) : v.i; }
static double p_num(V v) { return v.t == FLT ? v.f : v.t == STR ? atof(v.s) : (double)v.i; }
static int p_truth(V v) { return v.t == INT ? v.i != 0 : v.t == FLT ? v.f != 0 : v.t == STR ? v.n > 0 : v.t == LST || v.t == MAP ? v.l->n > 0 : v.t == FUN; }
static V b_str(V v) {
  char b[64];
  if (v.t == STR) return v;
  if (v.t == NIL) return p_s("nil");
  if (v.t == FUN) return p_s("<fn>");
  if (v.t == INT) snprintf(b, 64, "%ld", v.i); else if (v.t == FLT) snprintf(b, 64, "%.15g", v.f); else snprintf(b, 64, "<%s %ld>", v.t == MAP ? "map" : "list", v.l->n);
  return p_s(b);
}
static char *p_cstr(V v) { return v.t == NIL ? 0 : b_str(v).s; }
static void *p_ptr(V v) { return v.t == STR ? (void *)v.s : v.t == NIL ? 0 : (void *)v.i; }
static V p_fn(V (*f)(V *, V *), long arity) { V v = {FUN}; v.i = (long)f; v.n = arity; return v; }
static V p_callv(V f, int n, V *a) {
  if (f.t != FUN) rt("called value is not a function");
  if (f.n != n) rt("wrong argument count in call through a function value");
  return ((V (*)(V *, V *))f.i)(a, f.l ? f.l->a : 0);
}

/* ---------- lists and maps ---------- */
static void p_grow(L *l, int map) {
  if (l->n < l->cap) return;
  long cap = l->cap * 2 + 8;
  V *a = mem(cap * sizeof(V)); if (l->n) memcpy(a, l->a, l->n * sizeof(V)); l->a = a;
  if (map) { V *k = mem(cap * sizeof(V)); if (l->n) memcpy(k, l->k, l->n * sizeof(V)); l->k = k; }
  l->cap = cap;
}
static void p_push(L *l, V x) { p_grow(l, 0); l->a[l->n++] = x; }
static V b_list(int n, V *a) { V v = {LST}; v.l = mem(sizeof(L)); for (int i = 0; i < n; i++) p_push(v.l, a[i]); return v; }
static uint64_t p_hash(const char *s) { uint64_t h = 1469598103934665603u; for (; *s; s++) h = (h ^ (unsigned char)*s) * 1099511628211u; return h; }
static long p_slot(L *m, const char *k) {
  long mask = m->nix - 1, i = p_hash(k) & mask;
  while (m->ix[i] && strcmp(m->k[m->ix[i] - 1].s, k)) i = (i + 1) & mask;
  return i;
}
static void p_reindex(L *m, long size) {
  m->ix = mema(size * sizeof(long)); m->nix = size;
  for (long i = 0; i < m->n; i++) m->ix[p_slot(m, m->k[i].s)] = i + 1;
}
static long p_mfind(L *m, V key) { if (!m->n) return -1; V k = b_str(key); return m->ix[p_slot(m, k.s)] - 1; }
static void p_mset(L *m, V key, V x) {
  V k = b_str(key);
  long i = p_mfind(m, k);
  if (i >= 0) { m->a[i] = x; return; }
  p_grow(m, 1);
  if ((m->n + 1) * 2 > m->nix) p_reindex(m, m->nix ? m->nix * 2 : 16);
  m->k[m->n] = k; m->a[m->n] = x; m->ix[p_slot(m, k.s)] = m->n + 1; m->n++;
}
static V p_map(int n, V *a) { V v = {MAP}; v.l = mem(sizeof(L)); for (int i = 0; i < n; i += 2) p_mset(v.l, a[i], a[i + 1]); return v; }
static V p_copy_map(V m) { V c = p_map(0, 0); for (long i = 0; i < m.l->n; i++) p_mset(c.l, m.l->k[i], m.l->a[i]); return c; }
static V b_keys(V m) { V r = b_list(0, 0); if (m.t == MAP) for (long i = 0; i < m.l->n; i++) p_push(r.l, m.l->k[i]); return r; }
static V b_has(V m, V k) { return p_i(m.t == MAP && p_mfind(m.l, k) >= 0); }
static V b_del(V m, V k) {
  long i = m.t == MAP ? p_mfind(m.l, k) : -1;
  if (i < 0) return p_i(0);
  L *l = m.l; l->n--;
  memmove(l->a + i, l->a + i + 1, (l->n - i) * sizeof(V)); memmove(l->k + i, l->k + i + 1, (l->n - i) * sizeof(V));
  p_reindex(l, l->nix);
  return p_i(1);
}
static V b_type_of(V v) { static const char *t[] = { "nil", "int", "float", "string", "list", "map", "function" }; return p_s(t[v.t]); }
static void p_iterable(V v) { if (v.t != LST && v.t != MAP) rt("for needs a list or map"); }
static V p_item(V v, long i) { return v.t == MAP ? v.l->k[i] : v.l->a[i]; }

static V p_closure(V (*f)(V *, V *), long arity, int n, V *a) { V v = p_fn(f, arity); v.l = b_list(n, a).l; return v; }
static void rt_raise(V v) {
  Try *t = rt_top;
  if (t) { rt_top = t->prev; p_depth = t->depth; p_where = t->where; t->thrown = v; longjmp(t->jb, 1); }
  fflush(stdout); fprintf(stderr, "p: uncaught error at %s: %s\n", p_where, b_str(v).s); exit(1);
}
static void rt(const char *m) {
  if (rt_top && strcmp(m, "out of memory")) rt_raise(p_s(m));
  fflush(stdout); fprintf(stderr, "p: runtime error at %s: %s\n", p_where, m); exit(1);
}

static void rt_raise(V v);
static V *rt_box(V v) { V *p = mem(sizeof(V)); *p = v; return p; }

/* ---------- real threads ---------- */
static void gc_register(Th *t, char *top) { me = t; t->top = top; t->id = pthread_self(); t->running = 1; }
static void fork_prepare(void) { pthread_mutex_lock(&gc_mu); }
static void fork_parent(void) { pthread_mutex_unlock(&gc_mu); }
static void fork_child(void) { for (int i = 0; i < P_THREADS; i++) if (&th[i] != me) th[i].running = th[i].used = 0; pthread_mutex_unlock(&gc_mu); }
static void rt_main_thread(char *top) {
  struct sigaction a; memset(&a, 0, sizeof a); a.sa_flags = SA_RESTART; sigfillset(&a.sa_mask); sigdelset(&a.sa_mask, SIGINT); sigdelset(&a.sa_mask, SIGTERM);
  sem_init(&gc_ack, 0, 0);
  a.sa_handler = gc_stop; sigaction(SIG_STOP, &a, 0);
  a.sa_handler = gc_go; sigaction(SIG_GO, &a, 0);
  th[0].used = 1; gc_register(&th[0], top);
  pthread_atfork(fork_prepare, fork_parent, fork_child);
}
static void *rt_thread_main(void *slot) {
  Th *t = slot;
  pthread_mutex_lock(&gc_mu); gc_register(t, __builtin_frame_address(0)); pthread_mutex_unlock(&gc_mu);
  Try tr; rt_push(&tr);
  if (!setjmp(tr.jb)) { t->result = t->fn.n ? p_callv(t->fn, 1, (V[]){t->arg}) : p_callv(t->fn, 0, 0); rt_pop(&tr); }
  else { t->result = tr.thrown; t->failed = 1; }
  pthread_mutex_lock(&gc_mu); t->running = 0; pthread_mutex_unlock(&gc_mu);
  return 0;
}
static V rt_spawn(V f, V arg) {
  static long serial;
  if (f.t != FUN || f.n > 1) rt("thread_spawn needs a function taking at most one argument");
  Th *t = 0; pthread_t id; long number = 0;
  pthread_mutex_lock(&gc_mu);
  for (int i = 1; i < P_THREADS && !t; i++) if (!th[i].used) t = &th[i];
  if (t) { t->used = 1; t->failed = 0; t->fn = f; t->arg = arg; t->result = p_nil(); number = t->serial = ++serial; }
  int bad = t ? pthread_create(&id, 0, rt_thread_main, t) : 0;
  if (t && !bad) t->id = id; else if (t) t->used = 0;
  pthread_mutex_unlock(&gc_mu);
  if (!t || bad) rt("cannot start another thread");
  return p_i(number);
}
static V rt_join(V handle) {
  Th *t = 0; pthread_t id;
  pthread_mutex_lock(&gc_mu);
  for (int i = 1; i < P_THREADS; i++) if (th[i].used == 1 && th[i].serial == p_int(handle)) t = &th[i];
  if (t) { t->used = 2; id = t->id; }  /* claimed, so a second join fails cleanly */
  pthread_mutex_unlock(&gc_mu);
  if (!t || pthread_equal(id, pthread_self())) { if (t) t->used = 1; rt("not a joinable thread"); }
  pthread_join(id, 0);
  V result = t->result; int failed = t->failed;
  pthread_mutex_lock(&gc_mu); t->fn = t->arg = t->result = p_nil(); t->used = 0; pthread_mutex_unlock(&gc_mu);
  if (failed) rt_raise(result);
  return result;
}

/* ---------- builtins ---------- */
static V b_print(int n, V *a) { flockfile(stdout); for (int i = 0; i < n; i++) printf("%s%s", i ? " " : "", b_str(a[i]).s); puts(""); fflush(stdout); funlockfile(stdout); return p_nil(); }
static V b_len(V a) { return p_i(a.t == LST || a.t == MAP ? a.l->n : a.n); }
static V b_push(V l, V x) { if (l.t != LST) rt("push needs a list"); p_push(l.l, x); return p_nil(); }
static V b_pop(V l) { return l.t == LST && l.l->n ? l.l->a[--l.l->n] : p_nil(); }
static V b_join(V l, V sp) {
  if (l.t != LST) rt("join needs a list");
  long total = 0, at = 0, m = l.l->n; V sep = b_str(sp), *s = mem(m * sizeof(V));
  for (long i = 0; i < m; i++) { s[i] = b_str(l.l->a[i]); total += s[i].n + (i ? sep.n : 0); }
  V r = {STR}; r.n = total; r.s = mema(total + 1);
  for (long i = 0; i < m; i++) { if (i) { memcpy(r.s + at, sep.s, sep.n); at += sep.n; } memcpy(r.s + at, s[i].s, s[i].n); at += s[i].n; }
  return r;
}
static V b_substr(V a, V x, V y) { long s = p_int(x), e = p_int(y); if (s < 0) s = 0; if (e > a.n) e = a.n; return e > s ? p_sn(a.s + s, e - s) : p_s(""); }
static V b_find(V a, V b) { V h = b_str(a); char *p = strstr(h.s, b_str(b).s); return p_i(p ? p - h.s : -1); }
static V b_int(V a) { return p_i(p_int(a)); }
static V b_float(V a) { return p_f(p_num(a)); }
static V b_ord(V a) { return p_i(a.t == STR ? (unsigned char)a.s[0] : 0); }
static V b_chr(V a) { char c = (char)p_int(a); return p_sn(&c, 1); }
static V b_read_file(V p) {
  FILE *h = fopen(b_str(p).s, "rb"); if (!h) return p_nil();
  size_t cap = 4096, len = 0, got; char *b = malloc(cap);
  while (b && (got = fread(b + len, 1, cap - len, h)) > 0) { len += got; if (len == cap) b = realloc(b, cap *= 2); }
  fclose(h); if (!b) rt("out of memory");
  V r = p_sn(b, len); free(b); return r;
}
static V b_write_file(V p, V d) { FILE *h = fopen(b_str(p).s, "wb"); if (!h) return p_i(0); V s = b_str(d); int ok = fwrite(s.s, 1, s.n, h) == (size_t)s.n; return p_i(!fclose(h) && ok); }
static int p_status(int s) { return s < 0 ? 1 : WIFEXITED(s) ? WEXITSTATUS(s) : 128; }
static V b_pipe_write(V c, V d) { FILE *h = popen(b_str(c).s, "w"); if (!h) return p_i(1); V s = b_str(d); fwrite(s.s, 1, s.n, h); return p_i(p_status(pclose(h))); }
static V b_shell(V c) { fflush(stdout); return p_i(p_status(system(b_str(c).s))); }
static V p_argl;
static V b_args(void) { return p_argl; }
static V b_env(V n) { return p_s(getenv(b_str(n).s)); }
static V b_tmp_path(void) { char t[] = "/tmp/p_XXXXXX"; int fd = mkstemp(t); if (fd < 0) rt("mkstemp failed"); close(fd); return p_s(t); }
static V b_exit(V c) { exit((int)p_int(c)); return p_nil(); }
static V b_c_buf(V n) { void *p = calloc(1, p_int(n) > 0 ? p_int(n) : 1); if (!p) rt("out of memory"); return p_vp(p); }
static V b_c_text(V p) { return p_s(p_ptr(p)); }

/* ---------- operators ---------- */
static V p_cat(V a, V b) { a = b_str(a); b = b_str(b); V r = {STR}; r.n = a.n + b.n; r.s = mema(r.n + 1); memcpy(r.s, a.s, a.n); memcpy(r.s + a.n, b.s, b.n); return r; }
static V p_index(V a, V x) {
  if (a.t == MAP) { long j = p_mfind(a.l, x); return j < 0 ? p_nil() : a.l->a[j]; }
  long i = p_int(x);
  if (a.t == STR) return i >= 0 && i < a.n ? p_sn(a.s + i, 1) : p_s("");
  if (a.t != LST || i < 0 || i >= a.l->n) rt("index out of range");
  return a.l->a[i];
}
static void p_setix(V a, V x, V v) {
  if (a.t == MAP) { p_mset(a.l, x, v); return; }
  long i = p_int(x); if (a.t != LST || i < 0 || i >= a.l->n) rt("index out of range"); a.l->a[i] = v;
}
static int p_eqv(V a, V b) {
  if (a.t == STR && b.t == STR) return a.n == b.n && !strcmp(a.s, b.s);
  if (a.t == STR || b.t == STR) return 0;
  return a.t >= LST || b.t >= LST ? a.t == b.t && a.l == b.l && a.i == b.i : a.t == NIL || b.t == NIL ? a.t == b.t : p_num(a) == p_num(b);
}
static double p_cmp(V a, V b) { return a.t == STR && b.t == STR ? strcmp(a.s, b.s) : a.t == FLT || b.t == FLT ? p_num(a) - p_num(b) : (p_int(a) > p_int(b)) - (p_int(a) < p_int(b)); }
#define FL (a.t == FLT || b.t == FLT)
static V p_eq(V a, V b) { return p_i(p_eqv(a, b)); }
static V p_ne(V a, V b) { return p_i(!p_eqv(a, b)); }
static V p_lt(V a, V b) { return p_i(p_cmp(a, b) < 0); }
static V p_le(V a, V b) { return p_i(p_cmp(a, b) <= 0); }
static V p_gt(V a, V b) { return p_i(p_cmp(a, b) > 0); }
static V p_ge(V a, V b) { return p_i(p_cmp(a, b) >= 0); }
static V p_add(V a, V b) { return a.t == STR || b.t == STR ? p_cat(a, b) : FL ? p_f(p_num(a) + p_num(b)) : p_i(p_int(a) + p_int(b)); }
static V p_sub(V a, V b) { return FL ? p_f(p_num(a) - p_num(b)) : p_i(p_int(a) - p_int(b)); }
static V p_mul(V a, V b) { return FL ? p_f(p_num(a) * p_num(b)) : p_i(p_int(a) * p_int(b)); }
static V p_div(V a, V b) { if (FL) return p_f(p_num(a) / p_num(b)); if (!p_int(b)) rt("division by zero"); return p_i(p_int(a) / p_int(b)); }
static V p_mod(V a, V b) { if (!p_int(b)) rt("division by zero"); return p_i(p_int(a) % p_int(b)); }
static V p_neg(V a) { return a.t == FLT ? p_f(-a.f) : p_i(-p_int(a)); }
`
# ---------- tokenizer ----------
let KEYWORDS = ["class", "try", "catch", "throw", "struct", "fn", "let", "if", "else", "while", "for", "in", "return", "break", "continue", "and", "or", "not", "true", "false", "nil", "import"]
let LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
let DIGITS = "0123456789"

let tk = []
let tv = []
let tl = []
let pos = 0
let cur_file = ""

let includes = []
let links = []
let raw = []
let globals = []
let protos = []
let funcs = []
let main_body = []
let imported = []
let fn_names = []
let tmp_count = 0
let fn_arity = []
let fn_values = []
let global_names = []
let scope = []
let block_start = 0
let loops = 0
let in_fn = false
let short_name = ""
let captures = []
let outer = []
let lambda_count = 0
let boxed = false
let last_index = ""
let last_base = ""
let last_key = ""

fn contains(list, x) {
    for y in list { if y == x { return true } }
    return false
}
fn has_char(set, c) { return c != "" and find(set, c) >= 0 }
fn fail(msg) {
    let near = ""
    let line = 0
    if pos < len(tv) {
        near = tv[pos]
        line = tl[pos]
    }
    print("p: " + cur_file + ":" + str(line) + ": " + msg + " near '" + near + "'")
    exit(1)
}
fn add_tok(kind, val, line) {
    push(tk, kind)
    push(tv, val)
    push(tl, line)
}
fn lex(src) {
    let i = 0
    let line = 1
    let n = len(src)
    while i < n {
        let c = src[i]
        if c == "\n" {
            line = line + 1
            i = i + 1
        } else if c == " " or c == "\t" or c == "\r" {
            i = i + 1
        } else if c == "#" or (c == "/" and src[i + 1] == "/") {
            while i < n and src[i] != "\n" { i = i + 1 }
        } else if has_char(LETTERS, c) {
            let s = i
            while has_char(LETTERS, src[i]) or has_char(DIGITS, src[i]) { i = i + 1 }
            let word = substr(src, s, i)
            if contains(KEYWORDS, word) { add_tok("kw", word, line) } else { add_tok("id", word, line) }
        } else if has_char(DIGITS, c) {
            let s = i
            while has_char(DIGITS, src[i]) { i = i + 1 }
            if src[i] == "." and has_char(DIGITS, src[i + 1]) {
                i = i + 1
                while has_char(DIGITS, src[i]) { i = i + 1 }
            }
            add_tok("num", substr(src, s, i), line)
        } else if c == "\"" {
            let parts = []
            i = i + 1
            while i < n and src[i] != "\"" {
                let d = src[i]
                if d == "\\" {
                    i = i + 1
                    d = src[i]
                    if d == "n" { d = "\n" } else if d == "t" { d = "\t" } else if d == "r" { d = "\r" } else if d == "e" { d = chr(27) }
                }
                push(parts, d)
                i = i + 1
            }
            if i >= n { fail("unterminated string") }
            i = i + 1
            add_tok("str", join(parts, ""), line)
        } else if c == "`" {
            let s = i + 1
            i = s
            while i < n and src[i] != "`" {
                if src[i] == "\n" { line = line + 1 }
                i = i + 1
            }
            if i >= n { fail("unterminated raw string") }
            add_tok("str", substr(src, s, i), line)
            i = i + 1
        } else {
            let two = substr(src, i, i + 2)
            if two == "==" or two == "!=" or two == "<=" or two == ">=" or two == ".." {
                add_tok("op", two, line)
                i = i + 2
            } else {
                add_tok("op", c, line)
                i = i + 1
            }
        }
    }
    add_tok("eof", "", line)
}

# ---------- parser + emitter ----------
fn is_(s) { return (tk[pos] == "op" or tk[pos] == "kw") and tv[pos] == s }
fn eat(s) {
    if is_(s) {
        pos = pos + 1
        return true
    }
    return false
}
fn need(s) { if not eat(s) { fail("expected '" + s + "'") } }
fn next_val() {
    let v = tv[pos]
    pos = pos + 1
    return v
}
fn ident() {
    if tk[pos] != "id" { fail("expected name") }
    return next_val()
}
fn same_line() { return tl[pos] == tl[pos - 1] }
# report an error at the token just consumed
fn fail_prev(msg) {
    pos = pos - 1
    fail(msg)
}

fn cquote(s) {
    let out = ["\""]
    for i in 0..len(s) {
        let c = s[i]
        let o = ord(c)
        if c == "\\" { push(out, "\\\\") }
        else if c == "\"" { push(out, "\\\"") }
        else if c == "\n" { push(out, "\\n") }
        else if o < 32 or o > 126 or c == "?" {
            push(out, "\\" + str(o / 64) + str(o / 8 % 8) + str(o % 8))
        } else { push(out, c) }
    }
    push(out, "\"")
    return join(out, "")
}
fn lit(s) { return "p_sn(" + cquote(s) + ", " + str(len(s)) + ")" }

# ---------- names ----------
# a name from an enclosing function is captured by every closure on the way in
fn find_up(i, name) {
    if i < 0 { return false }
    let frame = outer[i]
    if contains(frame[0], name) or contains(frame[1], name) { return true }
    if find_up(i - 1, name) {
        push(frame[1], name)
        return true
    }
    return false
}
fn declared(name) {
    if contains(scope, name) or contains(captures, name) { return true }
    if find_up(len(outer) - 1, name) {
        push(captures, name)
        return true
    }
    return contains(global_names, name)
}
# In files with closures, classes or try, locals live in heap boxes: closures can
# change them, and they survive the longjmp behind throw.
fn decl(name, value) {
    if boxed { return "V *v_" + name + " = rt_box(" + value + ");\n" }
    return "V v_" + name + " = " + value + ";\n"
}
fn ref(name) {
    if boxed and (contains(scope, name) or contains(captures, name)) { return "(*v_" + name + ")" }
    return "v_" + name
}
# parameters of a function or method: the signature and the boxing code
fn signature_of(names) {
    let sig = []
    let head = []
    for p in names {
        if boxed {
            push(sig, "V p_" + p)
            push(head, decl(p, "p_" + p))
        } else { push(sig, "V v_" + p) }
    }
    if len(sig) == 0 { push(sig, "void") }
    return [join(sig, ", "), join(head, "")]
}
fn declare(name) {
    for i in block_start..len(scope) {
        if scope[i] == name { fail_prev("'" + name + "' is already declared in this block") }
    }
    push(scope, name)
}
fn scope_cut(n) { while len(scope) > n { pop(scope) } }
fn arity_of(name) {
    for i in 0..len(fn_names) { if fn_names[i] == name { return fn_arity[i] } }
    return -1
}

# Force left-to-right evaluation by binding each argument to a temporary.
fn new_tmp() {
    tmp_count = tmp_count + 1
    return "t" + str(tmp_count)
}
fn ordered(items, head, tail) {
    if len(items) < 2 { return head + join(items, ", ") + tail }
    let decl = []
    let names = []
    for it in items {
        let t = new_tmp()
        push(decl, "V " + t + " = " + it + "; ")
        push(names, t)
    }
    return "({ " + join(decl, "") + head + join(names, ", ") + tail + "; })"
}
fn array_call(head, items) {
    if len(items) == 0 { return head + "0, 0)" }
    return ordered(items, head + str(len(items)) + ", (V[]){", "})")
}
fn expr_list(end) {
    let items = []
    while not eat(end) {
        push(items, expr())
        if not eat(",") {
            need(end)
            break
        }
    }
    return items
}
fn literal_arg() {
    if tk[pos] != "str" { fail("expected a string literal") }
    return next_val()
}
fn c_arg() {
    let kind = ident()
    need("(")
    if kind == "c_const" {
        let text = literal_arg()
        need(")")
        return text
    }
    let e = expr()
    need(")")
    if kind == "c_int" { return "(int)p_int(" + e + ")" }
    if kind == "c_long" { return "p_int(" + e + ")" }
    if kind == "c_double" { return "p_num(" + e + ")" }
    if kind == "c_str" { return "p_cstr(" + e + ")" }
    if kind == "c_ptr" { return "p_ptr(" + e + ")" }
    if kind == "c_val" { return e }
    fail("c_call arguments must be c_int/c_long/c_double/c_str/c_ptr/c_val/c_const")
}
# c_call boxes the result, c_do ignores it, c_take boxes a malloc'd string and frees it
fn c_expr(name) {
    if name == "c_const" {
        let text = literal_arg()
        need(")")
        return "P_BOX(" + text + ")"
    }
    let target = literal_arg()
    let items = []
    while eat(",") { push(items, c_arg()) }
    need(")")
    let call = target + "(" + join(items, ", ") + ")"
    if name == "c_do" { return "(" + call + ", p_nil())" }
    if name == "c_take" { return "p_take(" + call + ")" }
    return "P_BOX(" + call + ")"
}
let BUILTINS = ["len", "push", "pop", "join", "substr", "find", "str", "int", "float", "ord", "chr", "read_file", "write_file", "pipe_write", "shell", "args", "env", "tmp_path", "exit", "c_buf", "c_text", "keys", "has", "del", "type_of"]
let BARITY = [1, 2, 1, 2, 3, 2, 1, 1, 1, 1, 1, 1, 2, 2, 1, 0, 1, 0, 1, 1, 1, 1, 2, 2, 1]
fn check_count(name, want, got) {
    if want != got { fail_prev("'" + name + "' takes " + str(want) + " argument(s), got " + str(got)) }
}
fn call_expr(name) {
    if declared(name) {
        let items = expr_list(")")
        return call_value(ref(name), items)
    }
    if name == "c_call" or name == "c_do" or name == "c_const" or name == "c_take" { return c_expr(name) }
    let at = pos - 2
    let items = expr_list(")")
    let want = arity_of(name)
    if want >= 0 {
        check_count(name, want, len(items))
        return ordered(items, "f_" + name + "(", ")")
    }
    if name == "print" { return array_call("b_print(", items) }
    for i in 0..len(BUILTINS) {
        if BUILTINS[i] == name {
            check_count(name, BARITY[i], len(items))
            return ordered(items, "b_" + name + "(", ")")
        }
    }
    pos = at
    fail("unknown function '" + name + "'")
}
fn call_value(target, items) {
    let t = new_tmp()
    let list = "0, 0"
    if len(items) > 0 { list = str(len(items)) + ", (V[]){" + join(items, ", ") + "}" }
    if len(items) < 2 { return "({ V " + t + " = " + target + "; p_callv(" + t + ", " + list + "); })" }
    let decl = []
    let names = []
    for it in items {
        let a = new_tmp()
        push(decl, "V " + a + " = " + it + "; ")
        push(names, a)
    }
    return "({ V " + t + " = " + target + "; " + join(decl, "") + "p_callv(" + t + ", " + str(len(items)) + ", (V[]){" + join(names, ", ") + "}); })"
}
fn map_literal() {
    let items = []
    while not eat("}") {
        if tk[pos] != "id" and tk[pos] != "str" { fail("expected map key") }
        push(items, lit(next_val()))
        need(":")
        push(items, expr())
        if not eat(",") {
            need("}")
            break
        }
    }
    return array_call("p_map(", items)
}
fn primary() {
    let kind = tk[pos]
    if kind == "num" {
        let v = next_val()
        if find(v, ".") >= 0 { return "p_f(" + v + ")" }
        return "p_i(" + v + "L)"
    }
    if kind == "str" { return lit(next_val()) }
    if eat("(") {
        let e = expr()
        need(")")
        return e
    }
    if eat("[") { return array_call("b_list(", expr_list("]")) }
    if eat("{") { return map_literal() }
    if eat("fn") { return lambda() }
    if eat("true") { return "p_i(1)" }
    if eat("false") { return "p_i(0)" }
    if eat("nil") { return "p_nil()" }
    let name = ident()
    if is_("(") and same_line() {
        pos = pos + 1
        return call_expr(name)
    }
    if declared(name) { return ref(name) }
    let want = arity_of(name)
    if want >= 0 {
        if not contains(fn_values, name) { push(fn_values, name) }
        return "p_fn(w_" + name + ", " + str(want) + ")"
    }
    fail_prev("undefined variable '" + name + "'")
}
fn param_list() {
    need("(")
    let params = []
    while not eat(")") {
        let p = ident()
        declare(p)
        push(params, p)
        eat(",")
    }
    return params
}
fn lambda() {
    lambda_count = lambda_count + 1
    let name = "w_lam" + str(lambda_count)
    let saved = [scope, captures, block_start, loops, in_fn]
    push(outer, [scope, captures])
    scope = []
    captures = []
    block_start = 0
    loops = 0
    in_fn = true
    let params = param_list()
    let body = block()
    let caught = captures
    pop(outer)
    scope = saved[0]
    captures = saved[1]
    block_start = saved[2]
    loops = saved[3]
    in_fn = saved[4]
    let head = []
    for i in 0..len(params) { push(head, decl(params[i], "a[" + str(i) + "]")) }
    for i in 0..len(caught) { push(head, "V *v_" + caught[i] + " = (V *)env[" + str(i) + "].i;\n") }
    push(protos, "static V " + name + "(V *a, V *env);\n")
    push(funcs, "static V " + name + "(V *a, V *env) {\n(void)a; (void)env;\nP_FN\n" + join(head, "") + body + "return p_nil();\n}\n")
    if len(caught) == 0 { return "p_fn(" + name + ", " + str(len(params)) + ")" }
    let values = []
    for x in caught { push(values, "p_vp(v_" + x + ")") }
    return "p_closure(" + name + ", " + str(len(params)) + ", " + str(len(caught)) + ", (V[]){" + join(values, ", ") + "})"
}
fn indexed(base, key) {
    let code = ordered([base, key], "p_index(", ")")
    last_index = code
    last_base = base
    last_key = key
    return code
}
fn postfix() {
    let e = primary()
    while true {
        if eat(".") {
            let key = ident()
            e = indexed(e, lit(key))
        } else if is_("[") and same_line() {
            pos = pos + 1
            let ix = expr()
            need("]")
            e = indexed(e, ix)
        } else if is_("(") and same_line() {
            pos = pos + 1
            let items = expr_list(")")
            e = call_value(e, items)
        } else { break }
    }
    return e
}
fn unary() {
    if eat("-") {
        let e = unary()
        return "p_neg(" + e + ")"
    }
    if eat("not") {
        let e = unary()
        return "p_i(!p_truth(" + e + "))"
    }
    return postfix()
}
let LEVELS = [["or"], ["and"], ["==", "!=", "<", "<=", ">", ">="], ["+", "-"], ["*", "/", "%"]]
let OPNAMES = ["==", "!=", "<", "<=", ">", ">=", "+", "-", "*", "/", "%"]
let OPFUNS = ["p_eq", "p_ne", "p_lt", "p_le", "p_gt", "p_ge", "p_add", "p_sub", "p_mul", "p_div", "p_mod"]
fn binary(level) {
    if level == 5 { return unary() }
    let a = binary(level + 1)
    while (tk[pos] == "op" or tk[pos] == "kw") and contains(LEVELS[level], tv[pos]) {
        let op = next_val()
        let b = binary(level + 1)
        if op == "or" { a = "p_i(p_truth(" + a + ") || p_truth(" + b + "))" }
        else if op == "and" { a = "p_i(p_truth(" + a + ") && p_truth(" + b + "))" }
        else {
            let i = 0
            while OPNAMES[i] != op { i = i + 1 }
            a = ordered([a, b], OPFUNS[i] + "(", ")")
        }
    }
    return a
}
fn expr() { return binary(0) }

# ---------- statements ----------
fn block() {
    need("{")
    let mark = len(scope)
    let outer = block_start
    block_start = mark
    let out = ["{\n"]
    while not eat("}") {
        if tk[pos] == "eof" { fail("missing '}'") }
        push(out, stmt())
    }
    scope_cut(mark)
    block_start = outer
    push(out, "}\n")
    return join(out, "")
}
fn loop_block() {
    loops = loops + 1
    let body = block()
    loops = loops - 1
    return body
}
fn if_stmt() {
    let cond = expr()
    let body = block()
    let out = "if (p_truth(" + cond + ")) " + body
    if eat("else") {
        if eat("if") {
            let rest = if_stmt()
            out = out + "else " + rest
        } else {
            let other = block()
            out = out + "else " + other
        }
    }
    return out
}
fn for_stmt() {
    let name = ident()
    need("in")
    let a = expr()
    let k = "k" + str(tmp_count) + "_" + str(pos)
    let range = eat("..")
    let b = ""
    if range { b = expr() }
    let mark = len(scope)
    push(scope, name)
    let body = loop_block()
    scope_cut(mark)
    if range {
        return "{ long " + k + " = p_int(" + a + "); long e" + k + " = p_int(" + b + ");\nfor (; " + k + " < e" + k + "; " + k + "++) { " + decl(name, "p_i(" + k + ")") + body + "} }\n"
    }
    return "{ V s" + k + " = " + a + "; p_iterable(s" + k + ");\nfor (long " + k + " = 0; " + k + " < s" + k + ".l->n; " + k + "++) { " + decl(name, "p_item(s" + k + ", " + k + ")") + body + "} }\n"
}
fn try_stmt() {
    let body = block()
    need("catch")
    let name = ident()
    let mark = len(scope)
    push(scope, name)
    let handler = block()
    scope_cut(mark)
    return "{ Try tr __attribute__((cleanup(rt_pop))); rt_push(&tr);\nif (!setjmp(tr.jb)) " + body + "else { " + decl(name, "tr.thrown") + handler + "} }\n"
}
fn assignment(start, e) {
    let target = last_index
    let base = last_base
    let key = last_key
    if tk[start] == "id" and tv[start + 1] == "=" {
        let name = tv[start]
        if not declared(name) { fail_prev("assignment to undeclared variable '" + name + "'") }
        let rhs = expr()
        return ref(name) + " = " + rhs + ";\n"
    }
    if e != target { fail_prev("bad assignment target") }
    let rhs = expr()
    return "{ V sv = " + rhs + "; V sa = " + base + "; V si = " + key + "; p_setix(sa, si, sv); }\n"
}
fn stmt() {
    let out = ""
    let where = "p_where = " + cquote(short_name + ":" + str(tl[pos])) + ";\n"
    if eat("let") {
        let name = ident()
        need("=")
        let e = expr()
        declare(name)
        let t = new_tmp()
        out = "V " + t + " = " + e + "; " + decl(name, t)
    } else if eat("if") { out = if_stmt() }
    else if eat("try") { out = try_stmt() }
    else if eat("throw") {
        let e = expr()
        out = "rt_raise(" + e + ");\n"
    }
    else if eat("while") {
        let cond = expr()
        let body = loop_block()
        out = "while (p_truth(" + cond + ")) " + body
    } else if eat("for") { out = for_stmt() }
    else if eat("return") {
        if not in_fn { fail_prev("return outside a function") }
        if is_("}") or is_(";") { out = "return p_nil();\n" }
        else {
            let e = expr()
            out = "return " + e + ";\n"
        }
    } else if eat("break") {
        if loops == 0 { fail_prev("break outside a loop") }
        out = "break;\n"
    } else if eat("continue") {
        if loops == 0 { fail_prev("continue outside a loop") }
        out = "continue;\n"
    } else {
        let start = pos
        let e = expr()
        if eat("=") { out = assignment(start, e) }
        else { out = "(void)" + e + ";\n" }
    }
    eat(";")
    return where + out
}
# emits one C function for a named function or a method
fn emit_function(cname, extra) {
    let saved = scope
    scope = []
    captures = []
    block_start = 0
    let names = param_list()
    if extra != "" {
        declare(extra)
        push(names, extra)
    }
    let sig = signature_of(names)
    push(protos, "static V " + cname + "(" + sig[0] + ");\n")
    in_fn = true
    let body = block()
    in_fn = false
    scope = saved
    block_start = 0
    push(funcs, "static V " + cname + "(" + sig[0] + ") {\nP_FN\n" + sig[1] + body + "return p_nil();\n}\n")
    return names
}
fn function() {
    let name = ident()
    emit_function("f_" + name, "")
}
# a class is a constructor; each method is a closure bound to the new object.
# b_NAME adds the methods, parents first, so a child's method replaces its parent's.
fn class_decl() {
    let name = ident()
    let parent = ""
    if tk[pos] == "id" and tv[pos] == "extends" {
        pos = pos + 1
        parent = ident()
    }
    need("{")
    let bind = []
    if parent != "" { push(bind, "b_" + parent + "(m);\nV sup = p_copy_map(m);\n") }
    let seen = []
    while not eat("}") {
        need("fn")
        let method = ident()
        if contains(seen, method) { fail_prev("method '" + method + "' is defined twice") }
        push(seen, method)
        let cname = "m_" + name + "__" + method
        let extra = ""
        if parent != "" { extra = "super" }
        let names = emit_function(cname, extra)
        let count = len(names)
        let env = ["m"]
        let pass = ["env[0]"]
        if parent != "" {
            count = count - 1
            push(env, "sup")
        }
        if count == 0 { fail_prev("method '" + method + "' needs a first parameter for the object") }
        for i in 1..count { push(pass, "a[" + str(i - 1) + "]") }
        if parent != "" { push(pass, "env[1]") }
        push(protos, "static V w_" + cname + "(V *a, V *env);\n")
        push(funcs, "static V w_" + cname + "(V *a, V *env) { (void)a; return " + cname + "(" + join(pass, ", ") + "); }\n")
        push(bind, "p_mset(m.l, " + lit(method) + ", p_closure(w_" + cname + ", " + str(count - 1) + ", " + str(len(env)) + ", (V[]){" + join(env, ", ") + "}));\n")
    }
    eat(";")
    push(protos, "static void b_" + name + "(V m);\n")
    push(funcs, "static void b_" + name + "(V m) {\n" + join(bind, "") + "}\n")
    let params = []
    let args = []
    for i in 0..arity_of(name) {
        push(params, "V a" + str(i))
        push(args, "a" + str(i))
    }
    let sig = join(params, ", ")
    let call = "p_callv(init, 0, 0)"
    if len(params) == 0 { sig = "void" }
    else { call = "p_callv(init, " + str(len(args)) + ", (V[]){" + join(args, ", ") + "})" }
    let body = "V m = p_map(2, (V[]){" + lit("__type") + ", " + lit(name) + "});\nb_" + name + "(m);\n"
    body = body + "if (p_mfind(m.l, " + lit("init") + ") >= 0) { V init = p_index(m, " + lit("init") + "); (void)" + call + "; }\n"
    push(protos, "static V f_" + name + "(" + sig + ");\n")
    push(funcs, "static V f_" + name + "(" + sig + ") {\n" + body + "return m;\n}\n")
}
fn structure() {
    let name = ident()
    need("{")
    let params = []
    let items = [lit("__type"), lit(name)]
    while not eat("}") {
        let field = ident()
        push(params, "V v_" + field)
        push(items, lit(field))
        push(items, "v_" + field)
        eat(",")
    }
    eat(";")
    let sig = "static V f_" + name + "(" + join(params, ", ") + ")"
    if len(params) == 0 { sig = "static V f_" + name + "(void)" }
    push(protos, sig + ";\n")
    push(funcs, sig + " { return p_map(" + str(len(items)) + ", (V[]){" + join(items, ", ") + "}); }\n")
}

# ---------- files and imports ----------
fn dir_of(path) {
    let i = len(path) - 1
    while i >= 0 and path[i] != "/" { i = i - 1 }
    if i < 0 { return "./" }
    return substr(path, 0, i + 1)
}
# a module beside the importing file silently replacing a system library is easy to miss
fn warn_shadow(name, d, from) {
    let sys = "/usr/lib/p-lang/lib/"
    let extra = env("P_LIB")
    if extra != nil { sys = extra + "/" }
    if d != sys and d == dir_of(from) and d != "/usr/lib/p-lang/lib/" and read_file(sys + name + ".p") != nil {
        shell("echo " + shq("p: note: " + d + name + ".p is used instead of the standard library '" + name + "'") + " >&2")
    }
}
fn find_lib(name, from) {
    let dirs = [dir_of(from), dir_of(from) + "lib/", "lib/"]
    if env("HOME") != nil { push(dirs, env("HOME") + "/.p/lib/") }
    push(dirs, "/usr/lib/p-lang/lib/")
    let extra = env("P_LIB")
    if extra != nil {
        let all = [extra + "/"]
        for d in dirs { push(all, d) }
        dirs = all
    }
    for d in dirs {
        let path = d + name + ".p"
        if path != from and read_file(path) != nil {
            warn_shadow(name, d, from)
            return path
        }
    }
    return nil
}
# Collect functions and globals first so uses may precede definitions.
fn add_name(name, count) {
    if arity_of(name) >= 0 { fail("function '" + name + "' is defined twice") }
    push(fn_names, name)
    push(fn_arity, count)
}
# number of names between the "(" or "{" at j and its closer
fn count_params(j) {
    let count = 0
    j = j + 1
    while j < len(tk) - 1 and tv[j] != ")" and tv[j] != "}" {
        if tk[j] == "id" { count = count + 1 }
        j = j + 1
    }
    return count
}
# Collect functions and globals first so uses may precede definitions.
fn scan_names() {
    boxed = false
    let depth = 0
    let class_depth = -1
    let class_name = ""
    let class_arity = 0
    let classes = []
    for i in 0..len(tk) - 1 {
        pos = i + 1
        if tk[i] == "op" and tv[i] == "{" { depth = depth + 1 }
        if tk[i] == "op" and tv[i] == "}" {
            depth = depth - 1
            if depth == class_depth {
                add_name(class_name, class_arity)
                push(classes, class_name)
                class_depth = -1
            }
        }
        if tk[i] == "kw" {
            let word = tv[i]
            if word == "try" or (word == "fn" and tv[i + 1] == "(") { boxed = true }
            if word == "class" {
                boxed = true
                class_name = tv[i + 1]
                class_depth = depth
                class_arity = 0
                if tv[i + 2] == "extends" {
                    if not contains(classes, tv[i + 3]) { fail("class '" + class_name + "' must extend a class defined earlier in the same file") }
                    class_arity = arity_of(tv[i + 3])
                }
            } else if word == "struct" { add_name(tv[i + 1], count_params(i + 2)) }
            else if word == "fn" and tk[i + 1] == "id" {
                if class_depth < 0 { add_name(tv[i + 1], count_params(i + 2)) }
                else if tv[i + 1] == "init" and depth == class_depth + 1 { class_arity = count_params(i + 2) - 1 }
            }
            if word == "let" and depth == 0 {
                if contains(global_names, tv[i + 1]) { fail("global '" + tv[i + 1] + "' is declared twice") }
                push(global_names, tv[i + 1])
            }
        }
    }
    pos = 0
}
fn base_name(path) { return substr(path, len(dir_of(path)), len(path)) }
fn unit(path) {
    let src = read_file(path)
    if src == nil {
        print("p: cannot read " + path)
        exit(1)
    }
    let old = [tk, tv, tl, pos, cur_file, short_name, boxed]
    tk = []
    tv = []
    tl = []
    pos = 0
    cur_file = path
    short_name = base_name(path)
    lex(src)
    scan_names()
    while tk[pos] != "eof" {
        if is_("fn") and tk[pos + 1] == "id" {
            pos = pos + 1
            function()
        } else if eat("class") { class_decl() }
        else if eat("struct") { structure() }
        else if eat("import") {
            let name = literal_arg()
            if not contains(imported, name) {
                push(imported, name)
                let lib = find_lib(name, path)
                if lib == nil { fail_prev("library not found: " + name) }
                unit(lib)
            }
        } else if tk[pos] == "id" and (tv[pos] == "c_include" or tv[pos] == "c_link" or tv[pos] == "c_code") {
            let what = next_val()
            need("(")
            let text = literal_arg()
            need(")")
            eat(";")
            if what == "c_include" {
                let line = "#include <" + text + ">\n"
                if not contains(includes, line) { push(includes, line) }
            } else if what == "c_link" {
                if not contains(links, " -l" + text) { push(links, " -l" + text) }
            } else { push(raw, text + "\n") }
        } else if eat("let") {
            let name = ident()
            need("=")
            let e = expr()
            eat(";")
            push(globals, "static V v_" + name + ";\n")
            push(main_body, "p_where = " + cquote(short_name + ":" + str(tl[pos - 1])) + ";\nv_" + name + " = " + e + ";\n")
        } else {
            let code = stmt()
            push(main_body, code)
        }
    }
    tk = old[0]
    tv = old[1]
    tl = old[2]
    pos = old[3]
    cur_file = old[4]
    short_name = old[5]
    boxed = old[6]
}
# adapters that let a P function be called through a value
fn wrappers() {
    let out = []
    for name in fn_values {
        let a = []
        for i in 0..arity_of(name) { push(a, "a[" + str(i) + "]") }
        push(out, "static V w_" + name + "(V *a, V *env) { (void)a; (void)env; return f_" + name + "(" + join(a, ", ") + "); }\n")
    }
    return join(out, "")
}
fn to_c(path) {
    includes = []
    links = []
    raw = []
    globals = []
    protos = []
    funcs = []
    main_body = []
    imported = []
    fn_names = []
    fn_arity = []
    fn_values = []
    global_names = []
    captures = []
    outer = []
    lambda_count = 0
    scope = []
    tmp_count = 0
    unit(path)
    let call_main = ""
    if arity_of("main") == 0 { call_main = "(void)f_main();\n" }
    let head = "#define _GNU_SOURCE\n" + join(includes, "") + RUNTIME + join(raw, "") + join(globals, "") + join(protos, "") + wrappers() + join(funcs, "")
    return head + "int main(int argc, char **argv) {\nrt_main_thread(__builtin_frame_address(0));\np_argl = b_list(0, 0);\nfor (int i = 1; i < argc; i++) p_push(p_argl.l, p_s(argv[i]));\n" + join(main_body, "") + call_main + "return 0;\n}\n"
}

# ---------- driver ----------
fn shq(s) {
    let out = ["'"]
    for i in 0..len(s) {
        if s[i] == "'" { push(out, "'\\''") } else { push(out, s[i]) }
    }
    push(out, "'")
    return join(out, "")
}
# C is fed to gcc on stdin so no temporary file name ends up in the binary.
fn build(path, out, static_link) {
    let code = to_c(path)
    if out[0] == "-" { out = "./" + out }
    let flags = "gcc -O2 -s -pthread -Werror=implicit-function-declaration -Werror=int-conversion -Werror=incompatible-pointer-types "
    if static_link { flags = flags + "-static " }
    return pipe_write(flags + "-x c - -o " + shq(out) + join(links, ""), code)
}
fn run_file(path, rest) {
    let bin = tmp_path()
    let status = build(path, bin, false)
    if status == 0 {
        let cmd = shq(bin)
        for a in rest { cmd = cmd + " " + shq(a) }
        status = shell(cmd)
    }
    shell("rm -f " + shq(bin))
    return status
}
fn selftest() {
    let src = tmp_path()
    write_file(src, "fn fib(n) { if n < 2 { return n } return fib(n-1) + fib(n-2) }\nlet a = [1,2,3]\na[1] = 40\nlet m = {x: 0}\nm.x = fib\nlet s = 0\nfor v in a { s = s + v }\nfor i in 0..5 { if i == 3 { break } s = s + i }\nlet w = 0\nwhile w < 4 { w = w + 1 if w == 2 { continue } s = s + w }\nlet base = 600\nlet g = fn(n) { return n + base }\nstruct S { a }\nlet caught = 0\ntry { throw S(g(10)) } catch e { caught = e.a }\nif s == 55 and m.x(15) == caught { print(\"selftest ok\") } else { print(\"selftest FAIL\", s) exit(1) }\n")
    let status = run_file(src, [])
    shell("rm -f " + shq(src))
    return status
}
# ---------- command line helpers ----------
let VERSION = "0.10.1"
let COMMANDS = [
    ["init", "", "create a project in the current directory"],
    ["new", "NAME", "create a project in a new directory"],
    ["build", "[--static]", "build the project into build/"],
    ["run", "[file.p] [args]", "compile and run a file or the project"],
    ["compile", "[--static] file.p [-o out]", "compile one file to a native binary"],
    ["check", "[file.p]", "report errors without building"],
    ["test", "", "run tests/*_test.p"],
    ["fmt", "[--check] [file.p ...]", "re-indent source files"],
    ["lint", "[file.p ...]", "check style and errors"],
    ["clean", "", "delete the project's build/ directory"],
    ["repl", "", "interactive prompt"],
    ["watch", "[file.p] [rounds]", "re-run a file whenever it changes"],
    ["bench", "[file.p] [runs]", "time a program"],
    ["libs", "", "list the standard libraries"],
    ["doc", "LIB", "show a library's functions"],
    ["search", "WORD", "find library functions by name"],
    ["add", "LIB", "copy a library into the project to customise it"],
    ["remove", "LIB [--global]", "delete a project or installed library"],
    ["stats", "[file.p ...]", "count lines, functions and imports"],
    ["tokens", "file.p", "print the token stream"],
    ["emit", "file.p", "print the generated C"],
    ["deb", "", "package the project as a .deb"],
    ["install", "[FILE.p|URL] [--global] [--force]", "install a library; with no source, the project binary"],
    ["uninstall", "[--prefix DIR]", "remove the installed project binary"],
    ["info", "", "show version and paths"],
    ["doctor", "", "check that required tools are present"],
    ["selftest", "", "check that the compiler works"],
    ["version", "", "show the version"],
    ["help", "[command]", "show help"]
]
fn die(msg) {
    print("p: " + msg)
    exit(1)
}
fn pad(s, n) {
    while len(s) < n { s = s + " " }
    return s
}
fn lines_of(text) {
    let out = []
    let start = 0
    for i in 0..len(text) {
        if text[i] == "\n" {
            push(out, substr(text, start, i))
            start = i + 1
        }
    }
    if start < len(text) { push(out, substr(text, start, len(text))) }
    return out
}
fn blank(c) { return c == " " or c == "\t" or c == "\r" or c == "\n" }
fn trim(s) {
    let a = 0
    let b = len(s)
    while a < b and blank(s[a]) { a = a + 1 }
    while b > a and blank(s[b - 1]) { b = b - 1 }
    return substr(s, a, b)
}
fn starts(s, p) { return substr(s, 0, len(p)) == p }
fn ends(s, p) { return len(s) >= len(p) and substr(s, len(s) - len(p), len(s)) == p }
fn made_of(s, set) {
    if len(s) == 0 { return false }
    for i in 0..len(s) { if not has_char(set, s[i]) { return false } }
    return true
}
fn exists(path) { return shell("test -e " + shq(path)) == 0 }
fn capture(cmd) {
    let t = tmp_path()
    shell("{ " + cmd + " ; } > " + shq(t) + " 2>/dev/null")
    let out = read_file(t)
    shell("rm -f " + shq(t))
    return out
}
fn must(cmd) { if shell(cmd) != 0 { die("command failed: " + cmd) } }
fn save(path, text) { if not write_file(path, text) { die("cannot write " + path) } }
# path of the running p, so sub-commands use the same compiler
fn self_cmd() { return shq(trim(capture("readlink /proc/$PPID/exe"))) }
fn lib_dir() {
    let extra = env("P_LIB")
    if extra != nil { return extra }
    if exists("/usr/lib/p-lang/lib") { return "/usr/lib/p-lang/lib" }
    return "lib"
}
fn lib_names() {
    let out = []
    for f in lines_of(capture("ls " + shq(lib_dir()))) {
        if ends(f, ".p") { push(out, substr(f, 0, len(f) - 2)) }
    }
    return out
}
fn lib_path(name) {
    if not made_of(name, LETTERS + DIGITS) { die("bad library name: " + name) }
    return lib_dir() + "/" + name + ".p"
}

# ---------- projects ----------
fn project() {
    let text = read_file("p.toml")
    if text == nil { die("no p.toml here (run: p init)") }
    let cfg = {name: "app", version: "0.1.0", main: "src/main.p"}
    for line in lines_of(text) {
        let eq = find(line, "=")
        if eq > 0 {
            let v = trim(substr(line, eq + 1, len(line)))
            if len(v) >= 2 and v[0] == "\"" { v = substr(v, 1, len(v) - 1) }
            cfg[trim(substr(line, 0, eq))] = v
        }
    }
    if not valid_name(cfg.name) { die("invalid project name in p.toml") }
    return cfg
}
fn valid_name(name) { return made_of(name, LETTERS + DIGITS + "-") and name[0] != "-" }
fn main_file(a, i) {
    if len(a) > i { return a[i] }
    return project().main
}
fn create(path, text) {
    if exists(path) {
        print("  kept    " + path)
        return nil
    }
    save(path, text)
    print("  created " + path)
}
fn cmd_init(root, name) {
    if not valid_name(name) { die("project name may use letters, digits, - and _ (got '" + name + "')") }
    if exists(root + "p.toml") { die("p.toml already exists") }
    must("mkdir -p " + shq(root + "src") + " " + shq(root + "lib") + " " + shq(root + "tests"))
    create(root + "p.toml", "name = \"" + name + "\"\nversion = \"0.1.0\"\nmain = \"src/main.p\"\n")
    create(root + "lib/hello.p", "fn hello_message(who) {\n    return \"Hello, \" + who + \"!\"\n}\n")
    create(root + "src/main.p", "import \"hello\"\n\nfn main() {\n    print(hello_message(\"" + name + "\"))\n}\n")
    create(root + "tests/hello_test.p", "import \"test\"\nimport \"hello\"\n\ntest_eq(hello_message(\"P\"), \"Hello, P!\", \"greeting\")\n")
    create(root + ".gitignore", "build/\n")
    create(root + "README.md", "# " + name + "\n\n    p run      # run\n    p test     # test\n    p build    # build into build/\n")
}
fn cmd_build(static_link) {
    let cfg = project()
    must("mkdir -p build")
    let out = "build/" + cfg.name
    if build(cfg.main, out, static_link) != 0 { exit(1) }
    print("built " + out)
    return out
}
fn cmd_test() {
    let files = lines_of(capture("ls tests/*_test.p"))
    if len(files) == 0 { die("no tests found (tests/*_test.p)") }
    let me = self_cmd()
    let failed = 0
    for f in files {
        print("== " + f)
        if shell(me + " run " + shq(f)) != 0 { failed = failed + 1 }
    }
    print(str(len(files) - failed) + " passed, " + str(failed) + " failed")
    if failed > 0 { exit(1) }
}
fn install_target(a) {
    let prefix = env("HOME") + "/.local"
    if len(a) == 3 and a[1] == "--prefix" { prefix = a[2] }
    else if len(a) != 1 { die("usage: p " + a[0] + " [--prefix DIR]") }
    return prefix + "/bin"
}
fn cmd_deb() {
    let cfg = project()
    if not made_of(cfg.name, "abcdefghijklmnopqrstuvwxyz0123456789-") or len(cfg.name) < 2 { die("a Debian package name needs 2+ lowercase letters, digits or -") }
    if not made_of(cfg.version, LETTERS + DIGITS + ".-+~") or not has_char(DIGITS, cfg.version[0]) { die("bad version in p.toml") }
    let arch = trim(capture("dpkg --print-architecture"))
    if arch == "" { die("dpkg not found") }
    must("rm -rf build/deb && mkdir -p build/deb/DEBIAN build/deb/usr/bin")
    if build(cfg.main, "build/deb/usr/bin/" + cfg.name, true) != 0 { exit(1) }
    save("build/deb/DEBIAN/control", "Package: " + cfg.name + "\nVersion: " + cfg.version + "\nArchitecture: " + arch + "\nMaintainer: unknown\nDescription: " + cfg.name + " (built with P)\n")
    let out = "build/" + cfg.name + "_" + cfg.version + "_" + arch + ".deb"
    must("chmod -R u=rwX,go=rX build/deb && dpkg-deb --root-owner-group --build build/deb " + shq(out))
}

# ---------- source tools ----------
# Scan one line, tracking open brackets and strings that span lines.
fn scan_line(line, st, number) {
    let i = 0
    while i < len(line) {
        let c = line[i]
        if st.quote != "" {
            if c == "\\" and st.quote == "\"" { i = i + 1 }
            else if c == st.quote { st.quote = "" }
        } else if c == "\"" or c == "`" { st.quote = c }
        else if c == "#" or (c == "/" and line[i + 1] == "/") { break }
        else if c == "{" or c == "[" or c == "(" { push(st.open, number) }
        else if c == "}" or c == "]" or c == ")" { pop(st.open) }
        i = i + 1
    }
}
# indent by the number of distinct lines that still have an open bracket
fn indent_level(open) {
    let n = 0
    let last = -1
    for x in open {
        if x != last { n = n + 1 }
        last = x
    }
    return n
}
fn format_source(text) {
    let out = []
    let st = {quote: "", open: []}
    let number = 0
    for line in lines_of(text) {
        number = number + 1
        let inside = st.quote != ""
        let body = line
        if not inside { body = trim(line) }
        let level = 0
        if not inside {
            let rest = []
            for x in st.open { push(rest, x) }
            let k = 0
            while k < len(body) and (body[k] == "}" or body[k] == "]" or body[k] == ")") {
                pop(rest)
                k = k + 1
            }
            level = indent_level(rest)
        }
        scan_line(line, st, number)
        if inside { push(out, line) }
        else {
            if st.quote != "" {
                # a string starts here: keep the line's tail exactly as written
                let a = 0
                while a < len(line) and (line[a] == " " or line[a] == "\t") { a = a + 1 }
                body = substr(line, a, len(line))
            }
            if body == "" { push(out, "") }
            else { push(out, pad("", level * 4) + body) }
        }
    }
    return join(out, "\n") + "\n"
}
fn source_files(a, from) {
    let out = []
    for i in from..len(a) { push(out, a[i]) }
    if len(out) == 0 {
        project()
        out = lines_of(capture("ls src/*.p lib/*.p tests/*.p"))
    }
    return out
}
fn read_source(path) {
    let text = read_file(path)
    if text == nil { die("cannot read " + path) }
    return text
}
fn cmd_fmt(a) {
    let check = len(a) > 1 and a[1] == "--check"
    let from = 1
    if check { from = 2 }
    let changed = 0
    for f in source_files(a, from) {
        let text = read_source(f)
        let new = format_source(text)
        if new != text {
            changed = changed + 1
            if check { print("needs formatting: " + f) }
            else {
                save(f, new)
                print("formatted " + f)
            }
        }
    }
    if check and changed > 0 { exit(1) }
}
fn cmd_lint(a) {
    let found = 0
    let me = self_cmd()
    for f in source_files(a, 1) {
        let n = 0
        for line in lines_of(read_source(f)) {
            n = n + 1
            let problems = []
            if find(line, "\t") >= 0 { push(problems, "tab character") }
            if len(line) > 100 { push(problems, "line longer than 100") }
            if line != "" and (ends(line, " ") or ends(line, "\t")) { push(problems, "trailing space") }
            for w in problems {
                print(f + ":" + str(n) + ": " + w)
                found = found + 1
            }
        }
        if shell(me + " check " + shq(f) + " > /dev/null") != 0 { found = found + 1 }
    }
    print(str(found) + " problem(s)")
    if found > 0 { exit(1) }
}
fn cmd_stats(a) {
    let total = [0, 0, 0]
    for f in source_files(a, 1) {
        let count = [0, 0, 0]
        for line in lines_of(read_source(f)) {
            count[0] = count[0] + 1
            if starts(trim(line), "fn ") { count[1] = count[1] + 1 }
            if starts(trim(line), "import ") { count[2] = count[2] + 1 }
        }
        print(pad(f, 32) + " lines " + pad(str(count[0]), 6) + " functions " + pad(str(count[1]), 5) + " imports " + str(count[2]))
        for i in 0..3 { total[i] = total[i] + count[i] }
    }
    print(pad("total", 32) + " lines " + pad(str(total[0]), 6) + " functions " + pad(str(total[1]), 5) + " imports " + str(total[2]))
}
fn cmd_tokens(path) {
    tk = []
    tv = []
    tl = []
    pos = 0
    cur_file = path
    lex(read_source(path))
    for i in 0..len(tk) - 1 { print(pad(str(tl[i]), 5) + pad(tk[i], 5) + tv[i]) }
}

# ---------- libraries ----------
fn signature(line) { return substr(line, 3, find(line, ")") + 1) }
fn cmd_doc(name) {
    let text = read_file(lib_path(name))
    if text == nil { die("no such library: " + name) }
    print("import \"" + name + "\"")
    for line in lines_of(text) {
        if starts(line, "fn ") { print("  " + signature(line)) }
        else if starts(line, "# ") { print(line) }
    }
}
fn cmd_search(word) {
    let hits = 0
    for name in lib_names() {
        for line in lines_of(read_source(lib_path(name))) {
            if starts(line, "fn ") and find(signature(line), word) >= 0 {
                print(pad(name, 14) + signature(line))
                hits = hits + 1
            }
        }
    }
    if hits == 0 { die("nothing matches '" + word + "'") }
}
fn cmd_add(name) {
    project()
    let text = read_file(lib_path(name))
    if text == nil { die("no such library: " + name) }
    if exists("lib/" + name + ".p") { die("lib/" + name + ".p already exists") }
    must("mkdir -p lib")
    save("lib/" + name + ".p", text)
    print("added lib/" + name + ".p")
}
fn cmd_remove(a) {
    let name = operand(a)
    let global = len(a) == 3 and a[2] == "--global"
    if not made_of(name, LETTERS + DIGITS) { die("bad library name: " + name) }
    let target = "lib/" + name + ".p"
    if global { target = global_lib_dir() + name + ".p" }
    else { project() }
    if not exists(target) { die(target + " does not exist") }
    must("rm -- " + shq(target))
    print("removed " + target)
}

# ---------- installed libraries ----------
fn global_lib_dir() {
    let home = env("HOME")
    if home == nil or home == "" { die("HOME is not set") }
    return home + "/.p/lib/"
}
fn install_library(a) {
    let source = a[1]
    let global = false
    let force = false
    for i in 2..len(a) {
        if a[i] == "--global" { global = true }
        else if a[i] == "--force" { force = true }
        else { die("usage: p install FILE.p|https://URL [--global] [--force]") }
    }
    if starts(source, "http://") { die("only https:// addresses are allowed") }
    if not ends(source, ".p") { die("a library source ends in .p: " + source) }
    let name = substr(base_name(source), 0, len(base_name(source)) - 2)
    if not made_of(name, "abcdefghijklmnopqrstuvwxyz0123456789_") { die("a library name uses lowercase letters, digits and _: " + name) }
    if exists(lib_path(name)) and not force { die("'" + name + "' is a standard library; use --force to replace it") }
    let dir = "lib/"
    if global { dir = global_lib_dir() }
    else { project() }
    let target = dir + name + ".p"
    if exists(target) and not force { die(target + " already exists; use --force to overwrite it") }
    let text = nil
    let remote = starts(source, "https://")
    if remote {
        let tmp = tmp_path()
        let status = shell("curl -fsSL --proto '=https' --proto-redir '=https' --max-filesize 1000000 -o " + shq(tmp) + " -- " + shq(source))
        if status == 0 { text = read_file(tmp) }
        shell("rm -f " + shq(tmp))
    } else { text = read_file(source) }
    if text == nil { die("cannot read " + source) }
    # translating to C reports mistakes without running any of the library
    let stage = tmp_path()
    shell("rm -f " + shq(stage))
    must("mkdir -m 700 " + shq(stage))
    save(stage + "/" + name + ".p", text)
    let bad = shell(self_cmd() + " check " + shq(stage + "/" + name + ".p") + " >/dev/null")
    shell("rm -rf " + shq(stage))
    if bad != 0 { die("not installed: " + source + " does not compile (p check " + source + ")") }
    must("mkdir -p " + shq(dir))
    save(target, text)
    print("installed " + target + "  (use it with: import \"" + name + "\")")
    if remote { print("Read it before you run it: a library can run any C code.") }
}
# ---------- run loops ----------
fn count_arg(a, i, fallback) {
    if len(a) <= i { return fallback }
    if not made_of(a[i], DIGITS) { die("expected a number, got " + a[i]) }
    return int(a[i])
}
fn cmd_bench(path, runs) {
    if runs < 1 { die("runs must be at least 1") }
    let bin = tmp_path()
    if build(path, bin, false) != 0 { exit(1) }
    let q = shq(bin)
    let script = "s=$(date +%s%N); i=0; while [ $i -lt " + str(runs) + " ]; do " + q + " >/dev/null || exit 1; i=$((i+1)); done; e=$(date +%s%N); echo \"" + str(runs) + " runs, average $(( (e - s) / " + str(runs) + " / 1000 )) us\""
    let status = shell(script)
    shell("rm -f " + q)
    exit(status)
}
fn cmd_watch(path, rounds) {
    let me = self_cmd()
    let last = ""
    let n = 0
    print("watching " + path + " (Ctrl-C to stop)")
    while rounds == 0 or n < rounds {
        let now = capture("stat -c %y " + shq(path))
        if now == "" { die("cannot read " + path) }
        if now != last {
            last = now
            n = n + 1
            shell(me + " run " + shq(path))
        }
        if n == rounds { break }
        if shell("sleep 1") != 0 { break }
    }
}
fn open_count(text) {
    let st = {quote: "", open: []}
    for line in lines_of(text) { scan_line(line, st, 0) }
    return len(st.open)
}
fn is_assignment(s) {
    let eq = find(s, " = ")
    return eq > 0 and made_of(substr(s, 0, 1), LETTERS) and not starts(s, "if ") and not starts(s, "while ") and not starts(s, "for ")
}
fn cmd_repl() {
    let me = self_cmd()
    let input = tmp_path()
    let program = tmp_path()
    let defs = ""
    let chunk = ""
    print("P " + VERSION + " - type exit to leave. Earlier definitions run again on every line.")
    while true {
        if chunk == "" { shell("printf 'p> ' >&2") } else { shell("printf '.. ' >&2") }
        if shell("IFS= read -r line && printf '%s\\n' \"$line\" > " + shq(input)) != 0 { break }
        chunk = chunk + read_file(input)
        if open_count(chunk) > 0 { continue }
        let s = trim(substr(chunk, 0, len(chunk) - 1))
        chunk = ""
        if s == "" { continue }
        if s == "exit" or s == "quit" { break }
        let keep = starts(s, "fn ") or starts(s, "class ") or starts(s, "struct ") or starts(s, "let ") or starts(s, "import ") or is_assignment(s)
        let code = s + "\n"
        if not keep and not starts(s, "print(") {
            save(program, defs + "print(" + s + ")\n")
            if shell(me + " check " + shq(program) + " >/dev/null 2>&1") == 0 { code = "print(" + s + ")\n" }
        }
        save(program, defs + code)
        if shell(me + " run " + shq(program)) == 0 and keep { defs = defs + code }
    }
    shell("rm -f " + shq(input) + " " + shq(program))
}

# ---------- environment ----------
fn cmd_info() {
    print("P " + VERSION)
    print("binary     " + trim(capture("readlink /proc/$PPID/exe")))
    print("libraries  " + lib_dir() + " (" + str(len(lib_names())) + ")")
    print("gcc        " + trim(capture("gcc -dumpfullversion")))
}
fn cmd_doctor() {
    let bad = 0
    let checks = [
        ["gcc", "command -v gcc", true],
        ["C headers", "echo '#include <stdio.h>' | gcc -E -x c - ", true],
        ["static linking", "echo 'int main(void){return 0;}' | gcc -static -x c - -o /dev/null", false],
        ["libraries", "test -f " + shq(lib_dir() + "/math.p"), true],
        ["curl (http, https, ftp)", "command -v curl", false],
        ["dpkg-deb (p deb)", "command -v dpkg-deb", false],
        ["libsqlite3-dev (sqlite lib)", "echo '#include <sqlite3.h>' | gcc -E -x c - ", false],
        ["openssl (wss)", "command -v openssl", false],
        ["mysql (mysql lib)", "command -v mysql", false]
    ]
    for c in checks {
        let ok = shell(c[1] + " >/dev/null 2>&1") == 0
        let word = "ok      "
        if not ok {
            word = "optional"
            if c[2] {
                word = "MISSING "
                bad = bad + 1
            }
        }
        print(word + " " + c[0])
    }
    if bad > 0 { exit(1) }
}
fn usage_of(c) { return "p " + c[0] + " " + c[1] }
fn cmd_help(name) {
    if name != "" {
        for c in COMMANDS {
            if c[0] == name {
                print(usage_of(c))
                print("  " + c[2])
                return nil
            }
        }
        die("no such command: " + name)
    }
    print("P " + VERSION)
    for c in COMMANDS { print("  " + pad(usage_of(c), 38) + c[2]) }
}
fn operand(a) {
    if len(a) < 2 {
        cmd_help(a[0])
        exit(1)
    }
    return a[1]
}
fn cmd_compile(a) {
    let out = "a.out"
    let input = nil
    let static_link = false
    let i = 1
    while i < len(a) {
        if a[i] == "--static" { static_link = true }
        else if a[i] == "-o" and i + 1 < len(a) {
            i = i + 1
            out = a[i]
        } else if input == nil { input = a[i] }
        else { die("unexpected argument: " + a[i]) }
        i = i + 1
    }
    if input == nil { die("usage: p compile [--static] file.p [-o out]") }
    if out == input { die("refusing to overwrite the input file") }
    exit(build(input, out, static_link))
}
fn cmd_run(a) {
    let rest = []
    let file = nil
    let from = 2
    if len(a) > 1 and a[1] != "--" { file = a[1] }
    else {
        file = project().main
        if len(a) == 1 { from = 1 }
    }
    for i in from..len(a) { push(rest, a[i]) }
    exit(run_file(file, rest))
}
fn main() {
    let a = args()
    if len(a) == 0 {
        cmd_help("")
        exit(1)
    }
    let cmd = a[0]
    if cmd == "help" or cmd == "--help" or cmd == "-h" {
        if len(a) > 1 { cmd_help(a[1]) } else { cmd_help("") }
    } else if cmd == "version" or cmd == "--version" { print("P " + VERSION + " (self-hosted)") }
    else if cmd == "selftest" { exit(selftest()) }
    else if cmd == "init" {
        let name = trim(capture("basename \"$PWD\""))
        if len(a) > 1 { name = a[1] }
        cmd_init("", name)
    } else if cmd == "new" {
        let name = operand(a)
        if not valid_name(name) { die("project name may use letters, digits, - and _") }
        if exists(name) { die(name + " already exists") }
        cmd_init(name + "/", name)
    } else if cmd == "build" { cmd_build(len(a) > 1 and a[1] == "--static") }
    else if cmd == "run" { cmd_run(a) }
    else if cmd == "compile" { cmd_compile(a) }
    else if cmd == "check" {
        to_c(main_file(a, 1))
        print("ok")
    } else if cmd == "emit" { print(to_c(operand(a))) }
    else if cmd == "test" { cmd_test() }
    else if cmd == "fmt" { cmd_fmt(a) }
    else if cmd == "lint" { cmd_lint(a) }
    else if cmd == "clean" {
        project()
        must("rm -rf build")
        print("removed build/")
    } else if cmd == "repl" { cmd_repl() }
    else if cmd == "watch" { cmd_watch(main_file(a, 1), count_arg(a, 2, 0)) }
    else if cmd == "bench" { cmd_bench(main_file(a, 1), count_arg(a, 2, 10)) }
    else if cmd == "libs" {
        let names = lib_names()
        for n in names { print(n) }
        print(str(len(names)) + " libraries in " + lib_dir())
    } else if cmd == "doc" { cmd_doc(operand(a)) }
    else if cmd == "search" { cmd_search(operand(a)) }
    else if cmd == "add" { cmd_add(operand(a)) }
    else if cmd == "remove" { cmd_remove(a) }
    else if cmd == "stats" { cmd_stats(a) }
    else if cmd == "tokens" { cmd_tokens(operand(a)) }
    else if cmd == "deb" { cmd_deb() }
    else if cmd == "install" and len(a) > 1 and a[1] != "--prefix" { install_library(a) }
    else if cmd == "install" {
        let dir = install_target(a)
        let bin = cmd_build(false)
        must("mkdir -p " + shq(dir) + " && cp " + shq(bin) + " " + shq(dir + "/"))
        print("installed " + dir + "/" + project().name)
    } else if cmd == "uninstall" {
        let target = install_target(a) + "/" + project().name
        if not exists(target) { die(target + " is not installed") }
        must("rm -- " + shq(target))
        print("removed " + target)
    } else if cmd == "info" { cmd_info() }
    else if cmd == "doctor" { cmd_doctor() }
    else if ends(cmd, ".p") {
        let b = ["run"]
        for x in a { push(b, x) }
        cmd_run(b)
    } else { die("unknown command '" + cmd + "' (try: p help)") }
}
