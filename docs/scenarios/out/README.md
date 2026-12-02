# Scenario diagrams

- Open `index.html` (the gallery) or any `<scenario id>.html` by double-clicking. They work offline: no network, no libraries.
- Rebuild everything: `python build-diagrams.py` (reads `../catalog.json`, writes 10 HTML files here; output is deterministic).
- Edit content in `../src/*.json`, run `python ../build-catalog.py`, then rebuild. Never edit the HTML by hand.
- Page code lives in `src/` (`style.css`, `dark.css`, `common.js`, `scenario.js`, `gallery.js`, two HTML templates).
- The Help me choose mapping and its assumptions are the `CHOOSER` table at the top of `build-diagrams.py`.
- Verify: `pip install playwright`, then `python tools/verify.py` (uses system Edge, rewrites `VERIFY.md` and `screens/`).
- Keys on a Timeline: left and right arrows step through; Tab moves between views.
