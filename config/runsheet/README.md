# Runsheet fragments

`scripts/New-PresenterRunsheet.ps1` assembles your presenter guide from these files. Each scenario in `config/scenarios/catalog.json` names the fragments it owns in its `runsheet` block, with the switches that turn each one on and an `order` that sets where it sits in the guide.

- `_opening.md` and `_close.md` are shared and always included.
- `_packages.md` is the staged 40-minute running order. `_package-executive-cut.md` and `_package-security-cut.md` are the packages built from what you selected; each is left out with a note when its parts are missing.
- Every other file belongs to one scenario. A fragment with a `slot` in the catalog is spliced into the `{{slot:name}}` (a block, then a blank line) or `{{inline:name}}` (as it is) token of another fragment instead of standing alone.
- A part is on when any of its `switches` is selected, all of its `with` switches are and none of its `without` switches are. A part marked `actual` looks at what you selected: an older saved guide always narrated SQL, so its other parts treat SQL as selected, but its SQL scene and plan row do not.
- The walk-through (`base-investigations-*.md`) is split so T09, T11 and SQL each bring only their own scene: the shared opening, response-plan and existing-investigation steps, one fragment each for the healthy Container App, the LOB investigation (`server-room-lob-investigation.md`, owned by the server room), the SQL scene and the optional Container App incident, and slots for the plan and timing rows. `{{n:step-NAME}}` and `{{n:seq-NAME}}` are the step and sequence numbers (they renumber when a step is left out), and `{{phrase:NAME}}` is a connecting phrase from `scripts/lib/SreRunsheet.psm1` that changes with the selection. With T09, T11 and SQL all on, those phrases read exactly as the guide did before it was split.
- `{{name}}` tokens are filled from your saved context. `{{diagram:<scenario id>}}` links that scenario's diagram.
- Fragments for scenarios that are not built yet are stubs that say so and link the diagram.

Edit a fragment, then run `.\tests\Invoke-Tests.ps1`: the golden files in `tests/golden/runsheet` show every change to the rendered guide.
