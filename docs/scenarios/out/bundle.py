"""Bundle the 11 generated pages into one self-contained file, out/gallery-bundle.html.

Why: a single published or e-mailed copy of index.html has no sibling files, so its links 404.
The bundle holds every page inside one file and swaps them into an iframe when a link is clicked.

Run after build-diagrams.py:  python bundle.py
"""
import glob, json, os, re

HERE = os.path.dirname(os.path.abspath(__file__))
pages = {}
for p in sorted(glob.glob(os.path.join(HERE, "*.html"))):
    name = os.path.basename(p)
    if name == "gallery-bundle.html":
        continue
    pages[name] = open(p, encoding="utf-8").read()
assert "index.html" in pages and len(pages) == 11, sorted(pages)

BRIDGE = """<script>(function(){document.addEventListener('click',function(e){var a=e.target.closest&&e.target.closest('a[href]');if(!a)return;var h=a.getAttribute('href');if(/^[a-z0-9-]+\\.html$/.test(h)){e.preventDefault();parent.postMessage({sreGo:h},'*');}});})();</script>"""

def bridged(html):
    return html.replace("</body>", BRIDGE + "</body>", 1)

data = {k: bridged(v) for k, v in pages.items()}
payload = json.dumps(data, ensure_ascii=False).replace("</", "<\\/")

shell = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Azure SRE Agent demo scenarios</title>
<style>html,body{margin:0;height:100%;background:#f4f5f9}iframe{border:0;width:100%;height:100vh;display:block}</style></head>
<body><iframe id="f" title="Scenario diagrams"></iframe>
<script>
var PAGES = __PAYLOAD__;
var f = document.getElementById('f');
function show(name, push) {
  if (!PAGES[name]) name = 'index.html';
  f.srcdoc = PAGES[name];
  if (push) history.pushState({p: name}, '', '#' + name.replace('.html', ''));
  document.title = name === 'index.html' ? 'Azure SRE Agent demo scenarios' : name.replace('.html', '');
}
window.addEventListener('message', function (e) { if (e.data && e.data.sreGo) show(e.data.sreGo, true); });
window.addEventListener('popstate', function (e) { show((e.state && e.state.p) || 'index.html', false); });
var start = location.hash.replace('#', '');
show(start ? start + '.html' : 'index.html', false);
</script></body></html>
"""
out = shell.replace("__PAYLOAD__", payload)
with open(os.path.join(HERE, "gallery-bundle.html"), "w", encoding="utf-8", newline="\n") as fh:
    fh.write(out)
print("gallery-bundle.html: %d KB, %d pages" % (len(out) // 1024, len(pages)))
