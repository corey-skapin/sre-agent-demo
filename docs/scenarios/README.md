# Scenario catalog and diagrams

`config/scenarios/catalog.json` is the single source of truth for every demo scenario: pitch, value, who it fits, what it needs, timings, whether it exists or is still to build, and the step-by-step timeline. The scripts, the generated tables, the presenter guide and the diagrams here all read it.

- `config/scenarios/src/*.json` is where you edit. `build-catalog.py` (this folder) merges it into `catalog.json` and validates it against `config/scenarios/catalog.schema.json`.
- `out/` holds the interactive HTML diagrams and gallery, generated from the catalog by `out/build-diagrams.py`. `out/bundle.py` packs them into one file, `out/gallery-bundle.html`, so a lone copy still works.
- Each scenario is `existing` (built and has run live) or `to-build` (not built or not yet proven live: today only the front door). Depths carry their own state and a `tested` line saying what was and was not tested live. The diagrams say so plainly. The catalog holds no run counts or dates: the dated record is the hand-written [status and evidence](../status-and-evidence.md).
- `scripts/Select-SreScenarios.ps1` reads the same catalog to list, describe and select scenarios. See [choosing a demo](../choosing-a-demo.md).

Rebuild everything from the repo root:

```powershell
python docs/scenarios/build-catalog.py
python docs/scenarios/out/build-diagrams.py
python docs/scenarios/out/bundle.py
```

Python 3.10 or later and the `jsonschema` package are needed for `build-catalog.py`. The diagram build uses only the standard library. CI runs these three commands and fails if any generated file changes, so commit the output with the source.
