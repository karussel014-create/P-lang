#!/usr/bin/env bash
# Builds site/p-libs.html from lib/*.p (run ./gen first). Needs only bash and coreutils.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p site
out=site/p-libs.html
GROUPS_=(
 "System and files|io fs path os sys args env config shell process thread async exec term time datetime"
 "Math and collections|math random array map set list stack queue sort search collections vector matrix physics ml ai"
 "Text and data formats|strings json csv xml yaml toml base64 hex hash crypto regex fmt parse"
 "Networking|http https tcp udp ws net url dns ftp mail request fetch server client api"
 "Developer tools|log debug test bench build pkg token ast lint compile bytecode vm gc type error plugin"
 "Interface, media and storage|color ui cli prompt table progress canvas image audio game db sqlite mysql cache"
 "C bindings|c c_math c_string c_stdio c_stdlib c_socket c_thread c_file c_mem c_process"
)
esc() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
listed=$(for g in "${GROUPS_[@]}"; do tr ' ' '\n' <<<"${g#*|}"; done | sort)
actual=$(for f in lib/*.p; do basename "$f" .p; done | sort)
[ "$listed" = "$actual" ] || { echo "group list does not match lib/"; exit 1; }
libs=$(wc -l <<<"$actual")
fns=$(cat lib/*.p | grep -c '^fn ')
{
cat <<'HTML'
<title>P Standard Library</title>
<meta name="claude:viewport-fit-sides" content="cover">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;600&family=IBM+Plex+Sans:wght@400;600&display=swap">
<style>
/* reference manual: grouped index beside a single column of entries */
:root { --bg:#f6f8f8; --panel:#ffffff; --fg:#17242a; --dim:#55696f; --line:#d5dfe1; --accent:#0b6e75;
  --sans:"IBM Plex Sans",system-ui,sans-serif; --mono:"IBM Plex Mono",ui-monospace,monospace; }
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) { --bg:#0f1719; --panel:#162124; --fg:#e2ecee; --dim:#93a8ad; --line:#27383c; --accent:#5cc6cd; color-scheme:dark } }
:root[data-theme="dark"] { --bg:#0f1719; --panel:#162124; --fg:#e2ecee; --dim:#93a8ad; --line:#27383c; --accent:#5cc6cd; color-scheme:dark }
body { background:var(--bg); color:var(--fg); font:15px/1.55 var(--sans) }
.wrap { max-width:1120px; margin:0 auto; padding-block:28px 60px; padding-left:max(16px,env(safe-area-inset-left,0px)); padding-right:max(16px,env(safe-area-inset-right,0px)) }
h1 { font:600 28px/1.2 var(--mono); margin:0 0 6px }
h2 { font-size:13px; letter-spacing:.08em; text-transform:uppercase; color:var(--dim); margin:32px 0 12px }
h3 { font:600 17px var(--mono); margin:0 }
p { max-width:65ch; margin:6px 0 }
a { color:var(--accent); text-decoration:none } a:hover { text-decoration:underline }
code, pre { font-family:var(--mono); font-size:13px }
pre { overflow-x:auto; margin:8px 0 0; padding:10px 12px; background:var(--bg); border:1px solid var(--line) }
input { width:100%; box-sizing:border-box; font:15px var(--mono); padding:10px 12px; margin:18px 0 4px; background:var(--panel); color:var(--fg); border:1px solid var(--line) }
:focus-visible { outline:2px solid var(--accent); outline-offset:2px }
.cols { display:grid; grid-template-columns:210px minmax(0,1fr); gap:28px }
nav { font:13px/1.9 var(--mono); position:sticky; top:env(safe-area-inset-top,0px); align-self:start; max-height:100vh; overflow:auto }
nav b { display:block; font-family:var(--sans); color:var(--dim); margin-top:12px }
nav a { display:inline-block; margin-right:10px }
.lib { background:var(--panel); border:1px solid var(--line); padding:14px 16px; margin-bottom:10px; min-width:0 }
.top { display:flex; flex-wrap:wrap; gap:6px 16px; align-items:baseline; justify-content:space-between }
.imp, .note { color:var(--dim) } .note { font-size:13px }
ul { list-style:none; margin:10px 0 0; padding:0; display:flex; flex-wrap:wrap; gap:4px 18px; font:13px var(--mono); overflow-wrap:anywhere }
details { margin-top:10px } summary { cursor:pointer; color:var(--accent) }
button { font:13px var(--sans); margin-top:6px; padding:4px 10px; background:var(--panel); color:var(--fg); border:1px solid var(--line); cursor:pointer }
.bar { display:flex; flex-wrap:wrap; gap:10px 14px; align-items:center; margin-top:20px }
.bar h2 { margin:0; flex:1 }
button.primary { background:var(--accent); color:var(--panel); border-color:var(--accent); font-weight:600; font-size:15px; padding:8px 16px; margin:0 }
button:disabled { opacity:.55; cursor:default }
form { background:var(--panel); border:1px solid var(--accent); padding:14px 16px; margin:12px 0 }
label { display:block; font-weight:600; margin-top:10px } label span { font-weight:400; color:var(--dim) }
form input { margin:4px 0 0 }
textarea { width:100%; box-sizing:border-box; min-height:220px; margin-top:4px; padding:10px 12px; font:13px/1.5 var(--mono); background:var(--bg); color:var(--fg); border:1px solid var(--line); tab-size:4; resize:vertical }
.actions { display:flex; flex-wrap:wrap; gap:8px; align-items:center; margin-top:10px }
.actions button { margin:0 }
.error { color:var(--accent); font-weight:600 }
#community { margin-bottom:8px } #community .lib { margin-top:10px }
@media (max-width:760px) { .cols { grid-template-columns:minmax(0,1fr) } nav { display:none } }
</style>
<div class="wrap">
HTML
echo "<h1>P Standard Library</h1>"
echo "<p>$libs libraries and $fns functions for P 0.10.1. Each one is a P file wrapping C and POSIX calls. Load one with <code>import \"name\"</code>.</p>"
echo "<p class=\"note\">Beta software. The MySQL library has not been tested. Networking libraries were tested against local servers only.</p>"
echo '<pre>import "math"
import "json"

print(math_sqrt(16))
print(json_encode({name: "P", ok: 1}))</pre>'
cat <<'HTML'
<div class="bar"><h2>Community libraries</h2><button type="button" class="primary" id="create" disabled>Create library</button></div>
<p class="note">Written by people who use this page, not part of the P package and not reviewed. To use one, copy its source into NAME.p and run p install NAME.p. A P library can run any C code on your computer, so read the source before you use it.</p>
<p class="note" id="status" role="status">Loading community libraries...</p>
<form id="form" hidden>
<label for="f-name">Name <span>2 to 30 lowercase letters, digits or _</span></label><input id="f-name" maxlength="30" autocomplete="off" spellcheck="false">
<label for="f-about">What it does</label><input id="f-about" maxlength="200" autocomplete="off">
<label for="f-code">Source <span>P code, up to 8000 characters</span></label><textarea id="f-code" maxlength="8000" spellcheck="false"></textarea>
<div class="actions"><button type="submit" class="primary" id="save">Publish library</button><button type="button" id="cancel">Cancel</button><span class="error" id="form-error" role="alert"></span></div>
</form>
<div id="community"></div>
HTML
echo '<input id="q" type="search" placeholder="Search a library or function, e.g. json or sha256" aria-label="Search libraries and functions">'
echo '<p class="note" id="count" aria-live="polite"></p><div class="cols"><nav aria-label="Libraries">'
for g in "${GROUPS_[@]}"; do
  echo "<b>${g%%|*}</b>"
  for n in ${g#*|}; do echo "<a href=\"#lib-$n\">$n</a>"; done
done
echo '</nav><main>'
for g in "${GROUPS_[@]}"; do
  echo "<section class=\"group\"><h2>${g%%|*}</h2>"
  for n in ${g#*|}; do
    f=lib/$n.p
    sigs=$(grep '^fn ' "$f" | sed 's/^fn \([^)]*)\).*/\1/' | esc)
    echo "<article class=\"lib\" id=\"lib-$n\" data-s=\"$n $(tr '\n' ' ' <<<"$sigs")\">"
    echo "<div class=\"top\"><h3>$n</h3><code class=\"imp\">import \"$n\"</code></div>"
    { grep '^# ' "$f" | tail -n +2 || true; } | esc | sed 's/^# \(.*\)/<p class="note">\1<\/p>/'
    echo "<ul>$(sed 's/.*/<li>&<\/li>/' <<<"$sigs")</ul>"
    printf '<details><summary>Source: lib/%s.p</summary><button type="button" class="copy">Copy source</button><pre>' "$n"
    esc < "$f"
    echo '</pre></details></article>'
  done
  echo '</section>'
done
cat <<'HTML'
</main></div></div>
<script>
const q = document.getElementById('q'), count = document.getElementById('count');
const standard = [...document.querySelectorAll('main .lib')].map(c => c.id.slice(4));
function filter() {
  const t = q.value.trim().toLowerCase();
  let n = 0;
  const cards = [...document.querySelectorAll('.lib')];
  for (const c of cards) { c.hidden = t && !c.dataset.s.toLowerCase().includes(t); if (!c.hidden) n++; }
  for (const g of document.querySelectorAll('.group')) g.hidden = !g.querySelector('.lib:not([hidden])');
  count.textContent = t ? (n ? n + ' of ' + cards.length + ' libraries match' : 'No library or function matches. Try a shorter word.') : '';
}

q.addEventListener('input', filter);
document.addEventListener('click', e => {
  if (!e.target.classList.contains('copy')) return;
  const b = e.target, pre = b.nextElementSibling;
  const select = () => { const r = document.createRange(); r.selectNodeContents(pre); const s = getSelection(); s.removeAllRanges(); s.addRange(r); b.textContent = 'Selected, press copy'; };
  navigator.clipboard.writeText(pre.textContent).then(() => b.textContent = 'Copied', select);
});
HTML
cat site_community.js
cat <<'HTML'
</script>
HTML
} > "$out"
echo "built $out: $libs libraries, $fns functions"
