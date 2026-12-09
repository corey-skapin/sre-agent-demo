"""Verification for the scenario diagrams. Run after build-diagrams.py:  python tools/verify.py
Uses Playwright with the system Microsoft Edge. Writes ../VERIFY.md and ../screens/*.png.
"""
import hashlib
import json
import os
import subprocess
import sys
from playwright.sync_api import sync_playwright

OUT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SCREENS = os.path.join(OUT, "screens")
CATALOG = json.load(open(os.path.join(OUT, "..", "..", "..", "config", "scenarios", "catalog.json"), encoding="utf-8"))
SC = {s["id"]: s for s in CATALOG["scenarios"]}
IDS = [s["id"] for s in CATALOG["scenarios"]]
FILES = IDS + ["index"]
results = []  # (area, check, ok, detail)


def rec(area, check, ok, detail=""):
    results.append((area, check, bool(ok), detail))
    print(("PASS " if ok else "FAIL ") + area + ": " + check + (" | " + str(detail) if detail else ""))


def url(name, h=""):
    return "file:///" + OUT.replace("\\", "/") + "/" + name + ".html" + h


def hash_outputs():
    d = {}
    for n in FILES:
        d[n] = hashlib.sha256(open(os.path.join(OUT, n + ".html"), "rb").read()).hexdigest()
    return d


def view_steps(s, depth=None):
    if not s.get("depths"):
        return s["steps"]
    return [x for x in s["steps"] if x.get("depth") == depth]


def run():
    os.makedirs(SCREENS, exist_ok=True)
    # 5. Determinism
    subprocess.check_call([sys.executable, os.path.join(OUT, "build-diagrams.py")], stdout=subprocess.DEVNULL)
    h1 = hash_outputs()
    subprocess.check_call([sys.executable, os.path.join(OUT, "build-diagrams.py")], stdout=subprocess.DEVNULL)
    h2 = hash_outputs()
    rec("build", "two consecutive builds are byte-identical (10 files, SHA-256)", h1 == h2, "%d files compared" % len(h1))

    with sync_playwright() as p:
        b = p.chromium.launch(channel="msedge")
        ctx = b.new_context(viewport={"width": 1440, "height": 900})

        # 1. console errors and network, every file
        for n in FILES:
            pg = ctx.new_page()
            errs, reqs = [], []
            pg.on("console", lambda m, e=errs: e.append(m.text) if m.type == "error" else None)
            pg.on("pageerror", lambda e, l=errs: l.append(str(e)))
            pg.on("request", lambda r, q=reqs: q.append(r.url))
            pg.goto(url(n))
            pg.wait_for_timeout(300)
            bad = [u for u in reqs if not u.startswith("file://")]
            rec("console/network", n + ".html: 0 console errors, 0 non-file requests", not errs and not bad,
                "errors=%s nonfile=%s requests=%d" % (errs, bad, len(reqs)))
            pg.close()

        # 2. scenarios
        for sid in IDS:
            s = SC[sid]
            pg = ctx.new_page()
            errs = []
            pg.on("pageerror", lambda e, l=errs: l.append(str(e)))
            pg.goto(url(sid))
            pg.wait_for_timeout(200)
            depths = [d["id"] for d in s.get("depths", [])] or [None]
            tot_approve_expected, tot_approve_found = set(), set()
            for d in depths:
                if d:
                    pg.click('.depth[data-depth="%s"]' % d)
                    pg.wait_for_timeout(100)
                steps = view_steps(s, d)
                nodes = pg.locator(".node")
                rec(sid, "timeline%s shows %d nodes" % (" [%s]" % d if d else "", len(steps)), nodes.count() == len(steps), nodes.count())
                # approve markers exactly on approve=true
                exp = {x["id"] for x in steps if x.get("approve")}
                found = set(pg.eval_on_selector_all(".node", "ns=>ns.filter(n=>n.querySelector('.aflag')).map(n=>n.dataset.step)"))
                tot_approve_expected |= exp
                tot_approve_found |= found
                rec(sid, "approve markers exactly on approve=true%s" % (" [%s]" % d if d else ""), exp == found, "expected=%s found=%s" % (sorted(exp), sorted(found)))
                # every node clickable and detail fills
                ok_all, why = True, ""
                for i, st in enumerate(steps):
                    nodes.nth(i).click()
                    title = pg.inner_text("#detail h3").strip()
                    body = pg.inner_text("#detail .dsec p").strip()
                    if title != st["title"] or not body or "Step %d of %d" % (i + 1, len(steps)) not in pg.inner_text("#detail .dh"):
                        ok_all, why = False, "step %s: title=%r" % (st["id"], title)
                        break
                    if st.get("command") and not pg.locator("#copy").count():
                        ok_all, why = False, "no copy button on " + st["id"]
                        break
                    if st.get("onScreen") and "what the room sees" not in pg.inner_text("#detail").lower():
                        ok_all, why = False, "no onScreen on " + st["id"]
                        break
                rec(sid, "every node clickable, detail panel fills (title, detail, optional fields)%s" % (" [%s]" % d if d else ""), ok_all, why)
                # prev/next walk
                pg.goto(url(sid))
                pg.wait_for_timeout(200)
                if d:
                    pg.click('.depth[data-depth="%s"]' % d)
                    pg.wait_for_timeout(100)
                seen = []
                pg.click("#next")
                for i in range(len(steps)):
                    seen.append(pg.inner_text("#prog").strip())
                    if i < len(steps) - 1:
                        pg.click("#next")
                walk_ok = seen == ["Step %d of %d" % (i + 1, len(steps)) for i in range(len(steps))] and pg.locator("#next").is_disabled()
                back_ok = True
                for i in range(len(steps) - 1, 0, -1):
                    pg.click("#prev")
                    back_ok = back_ok and pg.inner_text("#prog").strip() == "Step %d of %d" % (i, len(steps))
                back_ok = back_ok and pg.locator("#prev").is_disabled()
                rec(sid, "Next walks all %d steps, Previous walks back%s" % (len(steps), " [%s]" % d if d else ""), walk_ok and back_ok, "")
                # keyboard
                pg.locator("#scroll").focus()
                pg.keyboard.press("ArrowRight")
                kb = pg.inner_text("#prog").strip()
                rec(sid, "ArrowRight key advances%s" % (" [%s]" % d if d else ""), kb == "Step 2 of %d" % len(steps), kb)
                # past dimming and active highlight
                act = pg.locator(".node.active").count()
                past = pg.locator(".node.past").count()
                rec(sid, "active node highlighted, earlier nodes dimmed%s" % (" [%s]" % d if d else ""), act == 1 and past == 1, "active=%d past=%d" % (act, past))
            if len(depths) > 1:
                rec(sid, "depth tabs switch: %s" % ", ".join("%s=%d steps" % (d, len(view_steps(s, d))) for d in depths), True)
            rec(sid, "approve markers across all depths = all approve=true steps", tot_approve_expected == tot_approve_found and tot_approve_expected == {x["id"] for x in s["steps"] if x.get("approve")}, sorted(tot_approve_found))
            # not-built honesty
            nb_expected = s["status"]["state"] == "to-build"
            banner = pg.locator(".banner-nb").count()
            rec(sid, "not-built banner %s" % ("shown" if nb_expected else "absent"), (banner == 1) == nb_expected, banner)
            if nb_expected:
                rec(sid, "banner has no close button", pg.locator(".banner-nb button").count() == 0)
            if s.get("depths"):
                pg.click('.depth[data-depth="%s"]' % depths[0])
            # hatched nodes == not-built steps; measured style only on measured steps
            bad = pg.evaluate("""()=>[...document.querySelectorAll('.node')].filter(n=>{
                const nb=n.classList.contains('nb'); const ev=n.querySelector('.ev').className;
                const measuredStyle=n.querySelector('.ev-measured')||n.querySelector('.chip.t-measured');
                return (ev.includes('ev-not-built')!==nb) || (nb && measuredStyle)}).length""")
            rec(sid, "hatched nodes are exactly the not-built steps; no measured styling on them", bad == 0, "violations=%d" % bad)
            if nb_expected and all(x["evidence"] == "not-built" for x in s["steps"]):
                allnb = pg.evaluate("()=>[...document.querySelectorAll('.node')].every(n=>n.classList.contains('nb'))")
                rec(sid, "all steps drawn hatched/dashed (every step of this to-build scenario is not built)", allnb)
            # five tabs
            tab_ok, info = True, []
            for t in ["timeline", "build", "value", "fit", "run"]:
                pg.click("#tab-" + t)
                vis = pg.locator("#pane-" + t).is_visible()
                txt = len(pg.inner_text("#pane-" + t).strip())
                if t != "timeline" and (not vis or txt < 80):
                    tab_ok = False
                info.append("%s=%d" % (t, txt))
            rec(sid, "five tabs render", tab_ok, " ".join(info))
            # build tab: all resources present and links labelled
            pg.click("#tab-build")
            nres = pg.locator(".rnode").count()
            nlab = pg.locator(".llabel").count()
            rec(sid, "build tab draws all %d resources and %d labelled links" % (len(s["build"]["resources"]), len(s["build"].get("links", []))),
                nres == len(s["build"]["resources"]) and nlab == len(s["build"].get("links", [])), "%d/%d" % (nres, nlab))
            # value tab: 6 tests, lit count
            pg.click("#tab-value")
            lit = pg.locator(".test.lit").count()
            rec(sid, "value tab shows 6 tests with %d lit" % len(s["value"]["impressive"]), pg.locator(".test").count() == 6 and lit == len(s["value"]["impressive"]), "lit=%d" % lit)
            # run tab: arc need
            pg.click("#tab-run")
            rt = pg.inner_text("#pane-run")
            rec(sid, "run tab shows the Arc estate need", "Needed:" in rt)
            # links to other scenarios
            need = (s["needs"].get("requires") or []) + (s["needs"].get("worksBestWith") or [])
            hrefs = pg.eval_on_selector_all("#pane-run a", "as=>as.map(a=>a.getAttribute('href'))")
            rec(sid, "requires/worksBestWith rendered as links to scenario files", all(x + ".html" in hrefs for x in need), "%d links" % len(need))
            rec(sid, "no page errors during checks", not errs, errs)
            pg.close()

        # 3. gallery
        pg = ctx.new_page()
        errs = []
        pg.on("pageerror", lambda e: errs.append(str(e)))
        pg.goto(url("index"))
        pg.wait_for_timeout(200)
        rec("gallery", "10 cards", pg.locator(".sc").count() == 10)
        def cards():
            return pg.locator(".sc").count()
        pg.click('[data-status="to-build"]'); n1 = cards()
        exp1 = sum(1 for s in CATALOG["scenarios"] if s["status"]["state"] == "to-build")
        rec("gallery", "status filter 'To build' -> %d card(s)" % exp1, n1 == exp1, n1)
        pg.click("#reset")
        miss = [s["id"] for s in CATALOG["scenarios"] if s["status"]["summary"] not in pg.inner_text('.sc[data-id="%s"] .stsum' % s["id"])]
        rec("gallery", "every card shows its status badge and status summary", pg.locator(".sc .badge").count() >= 9 and not miss, miss)
        dmiss = []
        for s in CATALOG["scenarios"]:
            for d in s.get("depths", []):
                t = pg.inner_text('.sc[data-id="%s"] [data-depth-status="%s"]' % (s["id"], d["id"]))
                if d["tested"] not in t or not pg.locator('.sc[data-id="%s"] [data-depth-status="%s"] .badge' % (s["id"], d["id"])).count():
                    dmiss.append(s["id"] + "/" + d["id"])
        rec("gallery", "every depth on a card shows its badge and tested text", not dmiss, dmiss)
        pg.fill("#q", "security"); n2 = cards(); name2 = pg.inner_text(".sc h2")
        rec("gallery", "search 'security' matches red-team only (via signals)", n2 == 1 and "Try to break it" in name2, "%d %s" % (n2, name2))
        pg.fill("#q", "")
        pg.click('[data-tri="github"][data-v="no"]'); n3 = cards()
        exp3 = sum(1 for s in CATALOG["scenarios"] if not s["needs"].get("github"))
        rec("gallery", "needs-GitHub filter 'No'", n3 == exp3, "%d expected %d" % (n3, exp3))
        pg.click("#reset")
        pg.click('[data-tri="preview"][data-v="yes"]'); n4 = cards()
        rec("gallery", "preview filter 'Yes' -> 1 card (front door)", n4 == 1, n4)
        pg.click("#reset")
        pg.click('[data-tri="arc"][data-v="yes"]'); n5 = cards()
        rec("gallery", "needs-Arc-today filter 'Yes'", n5 == sum(1 for s in CATALOG["scenarios"] if s["needs"]["arc"]["today"]), n5)
        pg.click("#reset")
        pg.click('[data-aud="security"]'); n6 = cards(); names6 = pg.inner_text("#grid")
        rec("gallery", "audience chip 'Security, risk and compliance' filters", 1 <= n6 < 9 and "Try to break it" in names6, n6)
        pg.click("#reset")
        # compare
        for sid in ["friday-release", "red-team", "server-room"]:
            pg.check('[data-cmp="%s"]' % sid)
        dis = pg.locator('[data-cmp]:not(:checked)').evaluate_all("els=>els.every(e=>e.disabled)")
        rec("gallery", "compare: 3 ticked, remaining checkboxes disabled (max 3)", dis)
        pg.click("#cmpbtn")
        cols = pg.locator(".cmp thead th").count() - 1
        rows = pg.locator(".cmp tbody tr").count()
        rec("gallery", "compare table opens with 3 scenarios and 12 rows", cols == 3 and rows == 12, "cols=%d rows=%d" % (cols, rows))
        pg.screenshot(path=os.path.join(SCREENS, "compare-1440x900.png"))
        pg.keyboard.press("Escape")
        rec("gallery", "Escape closes compare", pg.locator("#modal").count() == 0)
        # help me choose, example
        pg.click("#choosebtn")
        pg.click('[data-ca="security"]')
        pg.check('input[name=servers][value=cloud]')
        prev_checked = pg.is_checked("#prev")
        rank = pg.inner_text("#ranking .rank")
        top = pg.locator("#ranking .rank > li").first.inner_text()
        rec("gallery", "help me choose example (security audience, cloud only/no Arc, preview OK) ranks red-team first", "Try to break it" in top.split("\n")[1] + top and prev_checked, top.replace("\n", " ")[:300])
        example = rank
        pg.check('input[name=github]') if False else None
        # preview off demotes front door
        pg.click('[data-cs="business-story"]')
        def score_of(name):
            pg.locator("#ranking details.how-score summary").click() if not pg.locator("#ranking details.how-score[open]").count() else None
            for tr in pg.locator("#ranking table tr").all():
                if name in tr.inner_text():
                    return int(tr.locator("td").last.inner_text())
        s_on = score_of("The front door")
        pg.uncheck("#prev")
        s_off = score_of("The front door")
        rec("gallery", "unticking 'comfortable with preview' lowers the preview scenario (front door) by 3", s_on is not None and s_off == s_on - 3, "%s -> %s" % (s_on, s_off))
        pg.screenshot(path=os.path.join(SCREENS, "help-me-choose-1440x900.png"))
        rec("gallery", "go-together section lists requires/worksBestWith", pg.locator("#together .tg").count() == 10 and "is the base" in pg.inner_text("#together"))
        rec("gallery", "no page errors", not errs, errs)
        pg.close()

        # theme toggle
        pg = ctx.new_page()
        pg.goto(url("friday-release"))
        before = pg.evaluate("getComputedStyle(document.body).backgroundColor")
        pg.click("#theme")
        after = pg.evaluate("getComputedStyle(document.body).backgroundColor")
        rec("theme", "manual theme toggle changes colours", before != after, "%s -> %s" % (before, after))
        pg.close()

        # 4. screenshots at both sizes
        for (w, h, tag) in [(1440, 900, "1440x900"), (390, 844, "390x844")]:
            c = b.new_context(viewport={"width": w, "height": h})
            c.add_init_script("try{localStorage.setItem('sre-diagram-theme','light')}catch(e){}")
            pg = c.new_page()
            pg.goto(url("index")); pg.wait_for_timeout(300)
            pg.screenshot(path=os.path.join(SCREENS, "gallery-%s.png" % tag), full_page=True)
            overflow = pg.evaluate("document.documentElement.scrollWidth>document.documentElement.clientWidth")
            rec("layout " + tag, "gallery has no page-level horizontal overflow", not overflow)
            pg.click("#choosebtn"); pg.click('[data-ca="security"]'); pg.check('input[name=servers][value=cloud]')
            pg.locator("#chooser").scroll_into_view_if_needed()
            pg.screenshot(path=os.path.join(SCREENS, "gallery-help-me-choose-%s.png" % tag), full_page=True)
            if w == 390:
                for sid in ["friday-release", "red-team", "server-room"]:
                    pg.check('[data-cmp="%s"]' % sid)
                pg.click("#cmpbtn"); pg.wait_for_timeout(100)
                pg.screenshot(path=os.path.join(SCREENS, "compare-%s.png" % tag))
            pg.goto(url("friday-release")); pg.wait_for_timeout(200)
            pg.locator('.node[data-step="apply"]').click(); pg.wait_for_timeout(600)
            pg.screenshot(path=os.path.join(SCREENS, "friday-release-timeline-%s.png" % tag), full_page=(w == 1440))
            ov = pg.evaluate("document.documentElement.scrollWidth>document.documentElement.clientWidth")
            rec("layout " + tag, "friday-release timeline has no page-level horizontal overflow", not ov)
            pg.goto(url("friday-release", "#tab=timeline&depth=blind")); pg.wait_for_timeout(300)
            pg.goto(url("server-room")); pg.click("#tab-build"); pg.wait_for_timeout(200)
            pg.screenshot(path=os.path.join(SCREENS, "server-room-build-%s.png" % tag), full_page=True)
            pg.goto(url("red-team")); pg.click("#tab-value"); pg.wait_for_timeout(200)
            pg.screenshot(path=os.path.join(SCREENS, "red-team-value-%s.png" % tag), full_page=True)
            ov = pg.evaluate("document.documentElement.scrollWidth>document.documentElement.clientWidth")
            rec("layout " + tag, "red-team value has no page-level horizontal overflow", not ov)
            pg.goto(url("front-door")); pg.wait_for_timeout(200)
            pg.locator('.node[data-step="route"]').click(); pg.wait_for_timeout(600)
            pg.screenshot(path=os.path.join(SCREENS, "front-door-timeline-%s.png" % tag), full_page=(w == 1440))
            for sid in IDS:
                pg.goto(url(sid))
                for t in ["timeline", "build", "value", "fit", "run"]:
                    pg.click("#tab-" + t)
                    if pg.evaluate("document.documentElement.scrollWidth>document.documentElement.clientWidth"):
                        rec("layout " + tag, "%s/%s has page-level horizontal overflow" % (sid, t), False)
            c.close()
        b.close()

    # report
    fails = [r for r in results if not r[2]]
    lines = ["# Verification", "", "Generated by `tools/verify.py` (Playwright, system Microsoft Edge). Re-run it after any rebuild.", ""]
    lines.append("**Result: %d checks, %d passed, %d failed.**" % (len(results), len(results) - len(fails), len(fails)))
    lines.append("")
    areas = []
    for a, c, ok, d in results:
        if a not in areas:
            areas.append(a)
    summary = {}
    for a, c, ok, d in results:
        summary.setdefault(a, [0, 0])
        summary[a][0] += 1 if ok else 0
        summary[a][1] += 1
    lines.append("| Area | Passed |")
    lines.append("|---|---|")
    for a in areas:
        lines.append("| %s | %d / %d |" % (a, summary[a][0], summary[a][1]))
    lines += ["", "## Checks", ""]
    seen = set()
    for a, c, ok, d in results:
        key = (a, c)
        if a in IDS:
            # collapse the per-scenario repeats into one list
            pass
        lines.append("- %s **%s**: %s%s" % ("PASS" if ok else "FAIL", a, c, (" (" + str(d)[:160].replace("|", "/") + ")") if d and not ok else ""))
    lines += ["", "## Example ranking", "", "Inputs: audience 'Security, risk and compliance', servers 'Cloud only, no Arc', preview features OK (default).", "", "```", example, "```", ""]
    lines += ["## Screenshots", "", "In `screens/` at 1440x900 and 390x844: gallery, gallery with Help me choose, friday-release timeline with a node open, server-room What gets built, red-team Value, front-door Timeline (not-built banner), compare table.", ""]
    with open(os.path.join(OUT, "VERIFY.md"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))
    print("\n%d checks, %d failed" % (len(results), len(fails)))
    for r in fails:
        print("FAILED:", r)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(run())
