#!/usr/bin/env python3
"""Build the scenario diagrams and the gallery from config/scenarios/catalog.json.

Usage:  python build-diagrams.py
Output: one <scenario id>.html per scenario plus index.html, in this folder.
Every output file is self-contained (inline CSS, JS, SVG and data) and the
build is deterministic: no timestamps, stable ordering, LF line endings.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "src")
CATALOG = os.path.join(HERE, "..", "..", "..", "config", "scenarios", "catalog.json")


def read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def dig(obj, path):
    for p in path.split("."):
        obj = obj[p]
    return obj


def embed(obj):
    """JSON safe to place inside a <script type=application/json> element."""
    s = json.dumps(obj, ensure_ascii=True, separators=(",", ":"))
    return s.replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")


def css():
    dark = read(os.path.join(SRC, "dark.css")).strip()
    root = ":root[data-theme=\"dark\"]{" + dark + "}\n@media (prefers-color-scheme: dark){:root:not([data-theme=\"light\"]){" + dark + "}}"
    return read(os.path.join(SRC, "style.css")).replace("/*ROOT_VARS*/", root)


def fill(template, values):
    out = template
    for k, v in values.items():
        out = out.replace("{{" + k + "}}", v)
    return out


def chooser_config(cat):
    # Help me choose: the mapping onto the catalog's signal tags lives in the catalog's own `chooser` block, so the gallery
    # and scripts/Select-SreScenarios.ps1 -Signals score from the same table. Every signal named is checked against the
    # catalog at build time, so a typo or a renamed signal fails the build instead of scoring zero.
    CHOOSER = cat["chooser"]
    by_id = {s["id"]: s for s in cat["scenarios"]}
    known = set()
    for s in cat["scenarios"]:
        known.update(s["fit"].get("signals", []))
    for group in ("audience", "story"):
        for c in CHOOSER[group]:
            for sig in c["signals"]:
                assert sig in known, "unknown signal %r in chooser group %r" % (sig, c["id"])
    for key in ("serversArc", "githubYes"):
        for sig in CHOOSER[key]["signals"]:
            assert sig in known, "unknown signal %r in %s" % (sig, key)
    shortest = {}
    for entry in CHOOSER["shortest"]:
        sid, minutes, path, quote = entry["scenario"], entry["minutes"], entry["path"], entry["quote"]
        val = dig(by_id[sid], path)
        text = " | ".join(val) if isinstance(val, list) else val
        assert quote in text, "quote for %s not found in %s" % (sid, path)
        shortest[sid] = {"minutes": minutes, "source": path, "quote": quote}
    return {
        "audience": CHOOSER["audience"],
        "story": CHOOSER["story"],
        "serversArc": CHOOSER["serversArc"],
        "githubYes": CHOOSER["githubYes"],
        "readiness": CHOOSER["readiness"],
        "shortest": shortest,
    }


def main():
    cat = json.loads(read(CATALOG))
    scenarios = sorted(cat["scenarios"], key=lambda s: (s.get("order", 999), s["id"]))
    style = css()
    common = read(os.path.join(SRC, "common.js"))
    base = {"CSS": style, "COMMON_JS": common}
    meta = {
        "asOf": cat.get("asOf", ""),
        "lanes": cat["lanes"],
        "stateLevels": cat["stateLevels"],
        "evidenceLevels": cat["evidenceLevels"],
        "impressiveTests": cat["impressiveTests"],
    }
    index = [{"id": s["id"], "name": s["name"], "state": s["status"]["state"]} for s in scenarios]

    tpl = read(os.path.join(SRC, "scenario.template.html"))
    js = read(os.path.join(SRC, "scenario.js"))
    for s in scenarios:
        data = dict(meta)
        # The runsheet block is for scripts/New-PresenterRunsheet.ps1; the pages do not use it.
        data["scenario"] = {k: v for k, v in s.items() if k != "runsheet"}
        data["index"] = index
        html = fill(tpl, dict(base, TITLE=s["name"] + " | SRE Agent demo scenario", DATA=embed(data), JS=js))
        write(os.path.join(HERE, s["id"] + ".html"), html)

    gtpl = read(os.path.join(SRC, "gallery.template.html"))
    gjs = read(os.path.join(SRC, "gallery.js"))
    trimmed = [{k: s[k] for k in ("id", "order", "name", "pitch", "switches", "status", "depths", "fit", "needs", "run") if k in s} for s in scenarios]
    gdata = dict(meta)
    gdata["scenarios"] = trimmed
    gdata["chooser"] = chooser_config(cat)
    words = {1: "One", 2: "Two", 3: "Three", 4: "Four", 5: "Five", 6: "Six", 7: "Seven", 8: "Eight", 9: "Nine", 10: "Ten"}
    write(os.path.join(HERE, "index.html"), fill(gtpl, dict(base, DATA=embed(gdata), JS=gjs, COUNT_WORD=words.get(len(scenarios), str(len(scenarios))))))

    # Guard rails: no em dashes in anything we add, and no network references.
    for name in [s["id"] + ".html" for s in scenarios] + ["index.html"]:
        text = read(os.path.join(HERE, name))
        assert "\u2014" not in text, name + " contains an em dash"
        assert not re.search(r"(src|href)\s*=\s*[\"']https?:", text), name + " has an external reference"
        assert not re.search(r"(@import|url\(\s*[\"']?https?:)", text), name + " has an external CSS reference"
    print("Built %d scenario pages and index.html" % len(scenarios))


if __name__ == "__main__":
    sys.exit(main())
