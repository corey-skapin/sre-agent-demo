"""Merge src/_header.json and src/<id>.json into catalog.json, then validate it.

Run: python build-catalog.py
Checks: JSON schema, lane ids, impressive-test ids, requires/worksBestWith ids, unique ids and switches,
step ids unique per scenario, step depth ids match depths, the first step of each scenario is in a known lane,
no GUID-like strings, no em dashes.
"""
import json, re, sys, pathlib

root = pathlib.Path(__file__).parent
src = root / "src"
header = json.loads((src / "_header.json").read_text(encoding="utf-8"))
scenarios = [json.loads(p.read_text(encoding="utf-8")) for p in sorted(src.glob("*.json")) if not p.name.startswith("_")]
scenarios.sort(key=lambda s: s["order"])
catalog = {**header, "scenarios": scenarios}
text = json.dumps(catalog, indent=2, ensure_ascii=False)
(root / "catalog.json").write_text(text + "\n", encoding="utf-8")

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
for s in scenarios:
    sid = s["id"]
    stepids = [st["id"] for st in s["steps"]]
    if len(set(stepids)) != len(stepids): errors.append(f"{sid}: duplicate step ids")
    depths = {d["id"] for d in s.get("depths", [])}
    for st in s["steps"]:
        if st["lane"] not in lanes: errors.append(f"{sid}/{st['id']}: unknown lane {st['lane']}")
        if st.get("depth") and st["depth"] not in depths: errors.append(f"{sid}/{st['id']}: unknown depth {st['depth']}")
        if depths and not st.get("depth"): errors.append(f"{sid}/{st['id']}: scenario has depths but step has none")
        if s["status"]["evidence"] == "not-built" and st["evidence"] in ("measured",):
            errors.append(f"{sid}/{st['id']}: measured timing in a not-built scenario")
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
    print(f"  {s['order']}. {s['id']:<20} {s['status']['evidence']:<14} steps={len(s['steps']):<3} switches={s['switches']}")
if errors:
    print("ERRORS:"); [print("  " + e) for e in errors]; sys.exit(1)
print("catalog OK")
