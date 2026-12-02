# Scenario catalog and diagrams

This folder is the starting point for catalog-driven scenario selection. It is not wired into the scripts yet.

- `catalog.json` is the single source of truth for every demo scenario: pitch, value, who it fits, what it needs, timings, evidence status and the step-by-step timeline. It is merged from `src/*.json` by `build-catalog.py`, which also validates it against `catalog.schema.json`.
- `out/` holds the interactive HTML diagrams and gallery, generated from the catalog by `out/build-diagrams.py`. `out/bundle.py` packs them into one file, `out/gallery-bundle.html`, so a lone copy still works.
- Two scenarios in the catalog are marked `not-built` (the front door and the cross-layer demo), and the red-team scenario is partly proven. The diagrams say so plainly.

Rebuild everything:

```powershell
python build-catalog.py
python out\build-diagrams.py
python out\bundle.py
```

Python 3.10 or later and the `jsonschema` package are needed for `build-catalog.py`. The diagram build uses only the standard library.
