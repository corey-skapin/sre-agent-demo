# Scenario diagrams

- Open `index.html` (the gallery) or any `<scenario id>.html` by double-clicking. They work offline: no network, no libraries.
- Rebuild everything from the repo root: `python docs/scenarios/out/build-diagrams.py` (reads `config/scenarios/catalog.json`, writes 10 HTML files here; output is deterministic).
- Edit content in `config/scenarios/src/*.json`, run `python docs/scenarios/build-catalog.py`, then rebuild. Never edit the HTML by hand.
- Page code lives in `src/` (`style.css`, `dark.css`, `common.js`, `scenario.js`, `gallery.js`, two HTML templates).
- The Help me choose mapping and its assumptions are the `chooser` block in `config/scenarios/src/_header.json`. `scripts/Select-SreScenarios.ps1 -Signals` scores from the same block.
- Verify: `pip install playwright`, then `python tools/verify.py` (uses system Edge, rewrites `VERIFY.md` and `screens/`).
- Keys on a Timeline: left and right arrows step through; Tab moves between views.
