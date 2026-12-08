"""Merge config/scenarios/src/_header.json and config/scenarios/src/<id>.json into config/scenarios/catalog.json, then validate it.

Run from anywhere: python docs/scenarios/build-catalog.py
Checks: JSON schema, lane ids, impressive-test ids, requires/worksBestWith ids, unique ids and switches,
step ids unique per scenario, step depth ids match depths, status is existing or to-build with no run history, the first step of each scenario is in a known lane,
switch traits and the default switches, runsheet fragments exist and are claimed once,
no GUID-like strings, no em dashes.
scripts/lib/SreScenarios.psm1 repeats the structural checks without Python; tests/Test-SreScenarios.ps1 keeps the two honest.
"""
import json, re, sys, pathlib

repo = pathlib.Path(__file__).resolve().parents[2]
root = repo / "config" / "scenarios"
src = root / "src"
header = json.loads((src / "_header.json").read_text(encoding="utf-8"))
scenarios = [json.loads(p.read_text(encoding="utf-8")) for p in sorted(src.glob("*.json")) if not p.name.startswith("_")]
scenarios.sort(key=lambda s: s["order"])
catalog = {**header, "scenarios": scenarios}
text = json.dumps(catalog, indent=2, ensure_ascii=False)
with open(root / "catalog.json", "w", encoding="utf-8", newline="\n") as fh:
    fh.write(text + "\n")

errors = []
try:
    import jsonschema
    schema = json.loads((root / "catalog.schema.json").read_text(encoding="utf-8"))
    for e in jsonschema.Draft202012Validator(schema).iter_errors(catalog):
        errors.append("schema: " + "/".join(str(x) for x in e.absolute_path) + ": " + e.message[:160])
except ImportError:
    print("jsonschema not installed; skipping schema validation")

lanes = {l["id"] for l in header["lanes"]}
tests = {t["id"] for t in header["impressiveTests"]}
ids = [s["id"] for s in scenarios]
if len(set(ids)) != len(ids): errors.append("duplicate scenario ids")
switches = [w for s in scenarios for w in s["switches"]]
if len(set(switches)) != len(switches): errors.append("a switch appears in two scenarios")
traits = header.get("switchTraits", {})
listed = set(switches)
for sw in header.get("defaultSwitches", []):
    if sw not in traits: errors.append(f"defaultSwitches names {sw}, which has no switchTraits entry")
for sw, trait in traits.items():
    if sw not in listed and trait["kind"] != "legacy": errors.append(f"switchTraits {sw} is in no scenario's switches and is not legacy")
    if trait.get("slot") and trait["slot"] != next((x["id"] for x in scenarios if sw in x["switches"]), None): errors.append(f"switchTraits {sw}: slot {trait['slot']} must be the id of the scenario that lists the switch")
    for need in trait.get("needs", []):
        if need["switch"] not in traits: errors.append(f"switchTraits {sw} needs unknown switch {need['switch']}")
chooser = header.get("chooser", {})
known_signals = {sig for s in scenarios for sig in s["fit"].get("signals", [])}
for group in ("audience", "story"):
    for c in chooser.get(group, []):
        for sig in c["signals"]:
            if sig not in known_signals: errors.append(f"chooser {c['id']} names unknown signal {sig}")
by_id = {s["id"]: s for s in scenarios}
for q in chooser.get("shortest", []):
    if q["scenario"] not in by_id: errors.append(f"chooser.shortest names unknown scenario {q['scenario']}")
orders = [s["runsheet"]["order"] for s in scenarios]
if len(set(orders)) != len(orders): errors.append("two scenarios share a runsheet order")
claimed = []
for s in scenarios:
    sid = s["id"]
    for part in s["runsheet"]["parts"]:
        claimed.append(part["file"])
        if not (repo / "config" / "runsheet" / part["file"]).is_file(): errors.append(f"{sid}: runsheet fragment config/runsheet/{part['file']} is missing")
        for sw in part["switches"] + part.get("with", []) + part.get("without", []):
            if sw not in listed: errors.append(f"{sid}: runsheet part {part['file']} names unknown switch {sw}")
        if part.get("depth") and part["depth"] not in {d["id"] for d in s.get("depths", [])}: errors.append(f"{sid}: runsheet part {part['file']} names unknown depth {part['depth']}")
if len(set(claimed)) != len(claimed): errors.append("a runsheet fragment is claimed twice")
for s in scenarios:
    sid = s["id"]
    stepids = [st["id"] for st in s["steps"]]
    if len(set(stepids)) != len(stepids): errors.append(f"{sid}: duplicate step ids")
    depths = {d["id"] for d in s.get("depths", [])}
    for st in s["steps"]:
        if st["lane"] not in lanes: errors.append(f"{sid}/{st['id']}: unknown lane {st['lane']}")
        if st.get("depth") and st["depth"] not in depths: errors.append(f"{sid}/{st['id']}: unknown depth {st['depth']}")
        if depths and not st.get("depth"): errors.append(f"{sid}/{st['id']}: scenario has depths but step has none")
    if s["status"]["state"] == "existing" and not any(d["state"] == "to-build" for d in s.get("depths", [])) and any(st["evidence"] == "not-built" for st in s["steps"]):
        errors.append(f"{sid}: an existing scenario has not-built steps but no to-build depth")
    for text_field in [("status.summary", s["status"]["summary"])] + [(f"depth {d['id']} tested", d["tested"]) for d in s.get("depths", [])]:
        if re.search(r"\d{1,2}/\d{1,2}/\d{4}|\b(November|December)\b|\b(once|twice|five times|ran live|run live)\b", text_field[1], re.I):
            errors.append(f"{sid}: {text_field[0]} carries run history; keep that in docs/status-and-evidence.md")
    for i in s["value"]["impressive"]:
        if i["test"] not in tests: errors.append(f"{sid}: unknown impressive test {i['test']}")
    for k in ("requires", "worksBestWith", "conflicts"):
        for ref in s["needs"].get(k, []):
            if ref not in ids: errors.append(f"{sid}: needs.{k} references unknown scenario {ref}")
    resnames = {r["name"] for r in s["build"]["resources"]}
    for l in s["build"].get("links", []):
        for end in (l["from"], l["to"]):
            if end not in resnames: errors.append(f"{sid}: link endpoint not a resource: {end}")
    if not any(st["lane"] == "approver" and st.get("approve") for st in s["steps"]) and s["run"]["approveClicks"].strip().startswith(("1", "2")):
        errors.append(f"{sid}: approveClicks says a click but no approve step")
if re.search(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", text): errors.append("GUID-like string present")
if "\u2014" in text: errors.append("em dash present")
for bad in ("sk-", "password", "secret:"):
    pass

print(f"scenarios: {len(scenarios)}; steps: {sum(len(s['steps']) for s in scenarios)}; chars: {len(text)}")
for s in scenarios:
    print(f"  {s['order']}. {s['id']:<20} {s['status']['state']:<14} steps={len(s['steps']):<3} switches={s['switches']}")
if errors:
    print("ERRORS:"); [print("  " + e) for e in errors]; sys.exit(1)
print("catalog OK")
