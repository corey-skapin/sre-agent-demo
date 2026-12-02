# Scenario catalog and diagrams

`config/scenarios/catalog.json` is the single source of truth for every demo scenario: pitch, value, who it fits, what it needs, timings, evidence status and the step-by-step timeline. The scripts, the generated tables, the presenter guide and the diagrams here all read it.

- `config/scenarios/src/*.json` is where you edit. `build-catalog.py` (this folder) merges it into `catalog.json` and validates it against `config/scenarios/catalog.schema.json`.
- `out/` holds the interactive HTML diagrams and gallery, generated from the catalog by `out/build-diagrams.py`. `out/bundle.py` packs them into one file, `out/gallery-bundle.html`, so a lone copy still works.
- Two scenarios in the catalog are marked `not-built` (the front door and the cross-layer demo), and the red-team scenario is partly proven and has no switch yet. The diagrams say so plainly.
- `scripts/Select-SreScenarios.ps1` reads the same catalog to list, describe and select scenarios. See [choosing a demo](../choosing-a-demo.md).

Rebuild everything from the repo root:

```powershell
python docs/scenarios/build-catalog.py
python docs/scenarios/out/build-diagrams.py
python docs/scenarios/out/bundle.py
```

Python 3.10 or later and the `jsonschema` package are needed for `build-catalog.py`. The diagram build uses only the standard library. CI runs these three commands and fails if any generated file changes, so commit the output with the source.
