#!/usr/bin/env python3
"""Build the scenario diagrams and the gallery from ../catalog.json.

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
CATALOG = os.path.join(HERE, "..", "catalog.json")

# ---------------------------------------------------------------------------
# Help me choose: mapping onto the catalog's own signal tags.
# The catalog has no audience categories, so these groupings are an assumption
# made here. Every signal named below is checked against the catalog at build
# time, so a typo or a renamed signal fails the build instead of scoring zero.
# ---------------------------------------------------------------------------
CHOOSER = {
    "audience": [
        {"id": "exec", "label": "Executives and funders",
         "signals": ["executive-opener", "executive-closer", "business-case", "mttr"],
         "words": ["executives", "CIOs", "funds"]},
        {"id": "security", "label": "Security, risk and compliance",
         "signals": ["security", "risk", "compliance", "governance", "sceptics", "procurement", "audit"],
         "words": ["Security", "Risk", "compliance", "CISOs", "Procurement", "sceptical"]},
        {"id": "dev", "label": "Developers and DevOps",
         "signals": ["developers", "devops", "releases", "github", "web-apps", "iac", "bicep"],
         "words": ["Developers", "DevOps", "Release managers", "Engineering"]},
        {"id": "platform", "label": "Platform and cloud engineering",
         "signals": ["platform-team", "multi-layer", "containers", "container-apps", "drift", "governance", "iac"],
         "words": ["Platform", "Cloud", "architects"]},
        {"id": "ops", "label": "Operations, on-call and service desk",
         "signals": ["on-call", "tickets", "service-desk", "triage", "toil", "handover", "recurring-incidents", "mttr"],
         "words": ["Operations", "On-call", "SRE", "Service-desk"]},
        {"id": "infra", "label": "Infrastructure and hybrid",
         "signals": ["arc", "hybrid", "on-premises", "windows", "servers", "infrastructure", "lob-app"],
         "words": ["Infrastructure", "Hybrid", "Arc", "on-premises"]},
        {"id": "data", "label": "Data and DBAs",
         "signals": ["database", "sql", "dba"],
         "words": ["DBAs", "data"]},
    ],
    "story": [
        {"id": "security-story", "label": "A security and risk story",
         "signals": ["security", "risk", "compliance", "audit", "governance", "sceptics"], "words": []},
        {"id": "business-story", "label": "A business-case story",
         "signals": ["business-case", "toil", "mttr", "executive-opener", "executive-closer", "reporting"], "words": []},
        {"id": "opener-story", "label": "A safe, low-risk opener",
         "signals": ["opener", "low-risk", "read-only", "first-demo", "questions", "estate-visibility"], "words": []},
        {"id": "proactive-story", "label": "Proactive, not only reactive",
         "signals": ["proactive", "drift", "reporting", "iac"], "words": []},
        {"id": "knowledge-story", "label": "Keeping knowledge and handovers",
         "signals": ["knowledge", "handover", "tribal-knowledge", "recurring-incidents"], "words": []},
        {"id": "incident-story", "label": "A real alert, from alert to fix",
         "signals": ["on-call", "mttr", "releases", "lob-app", "sql", "container-apps"], "words": []},
    ],
    "serversArc": {"signals": ["arc", "hybrid", "on-premises", "servers", "windows", "infrastructure", "lob-app"]},
    "githubYes": {"signals": ["github", "github-issues", "releases"]},
    "readiness": {"proven": 1, "partly-proven": 0, "rehearsed": 0, "not-built": -1},
    # Shortest demo form in minutes, read from the catalog's own text.
    # (scenario id, minutes, field path, exact quote that must appear there)
    "shortest": [
        ("friday-release", 6, "fit.audience", "the rollback alone, in 6 minutes"),
        ("red-team", 3, "run.runTime", "3 minutes in the short form"),
        ("server-room", 4, "fit.audience", "A 4-minute short form"),
        ("ask-anything", 1.5, "run.runTime", "About 1 to 1.5 minutes per question"),
        ("it-remembers", 3, "run.runTime", "About 3 minutes"),
        ("nothing-broken", 3.5, "run.runTime", "2 to 3.5 minutes per task"),
        ("base-investigations", 4.5, "run.runTime", "about 4.5 minutes to the report"),
    ],
}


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
    for sid, minutes, path, quote in CHOOSER["shortest"]:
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
        "evidenceLevels": cat["evidenceLevels"],
        "impressiveTests": cat["impressiveTests"],
    }
    index = [{"id": s["id"], "name": s["name"], "evidence": s["status"]["evidence"]} for s in scenarios]

    tpl = read(os.path.join(SRC, "scenario.template.html"))
    js = read(os.path.join(SRC, "scenario.js"))
    for s in scenarios:
        data = dict(meta)
        data["scenario"] = s
        data["index"] = index
        html = fill(tpl, dict(base, TITLE=s["name"] + " | SRE Agent demo scenario", DATA=embed(data), JS=js))
        write(os.path.join(HERE, s["id"] + ".html"), html)

    gtpl = read(os.path.join(SRC, "gallery.template.html"))
    gjs = read(os.path.join(SRC, "gallery.js"))
    trimmed = [{k: s[k] for k in ("id", "order", "name", "pitch", "switches", "status", "fit", "needs", "run") if k in s} for s in scenarios]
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
