# Runsheet fragments

`scripts/New-PresenterRunsheet.ps1` assembles your presenter guide from these files. Each scenario in `config/scenarios/catalog.json` names the fragments it owns in its `runsheet` block, with the switches that turn each one on and an `order` that sets where it sits in the guide.

- `_opening.md` and `_close.md` are shared and always included.
- `_packages.md` is the staged 40-minute running order. `_package-executive-cut.md` and `_package-security-cut.md` are the packages built from what you selected; each is left out with a note when its parts are missing.
- Every other file belongs to one scenario. A fragment with a `slot` in the catalog is spliced into the `{{slot:name}}` or `{{inline:name}}` token of another fragment instead of standing alone.
- `{{name}}` tokens are filled from your saved context. `{{diagram:<scenario id>}}` links that scenario's diagram.
- Fragments for scenarios that are not built yet are stubs that say so and link the diagram.

Edit a fragment, then run `.\tests\Invoke-Tests.ps1`: the golden files in `tests/golden/runsheet` show every change to the rendered guide.
