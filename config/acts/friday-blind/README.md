Slot folder for the Friday release blind depth (sre.fridayDepth blind).

`instructions.txt` is appended to the Friday release handler's instructions. It teaches the handler to cope with intermittent faults, with a fault that fails
nothing, with two alerts firing at once and with a repository clone on the wrong branch, and to name the file, the lines and the mechanism of a suspected
cause (or the evidence it lacks) instead of only the symptom and the redeploy. It names no bank entry and leaks no kind of fault.

`hooks/blind-closing-check.md` is a second Stop hook, written by `Invoke-SreFridayBlindApply` (the scaffold has no hooks folder). It asks the closing summary
of a release regression to name a suspected code location and its mechanism, or to say why it cannot. The Friday release's own closing check
(`config/t12/hooks/release-closing-check.md`) is untouched and still runs.

The depth adds no skill, agent, scheduled task or tool-policy rule: Review mode and the GitHub `ask` policy are exactly the Friday release's.
The page is docs/friday-blind.md. The rules are in docs/contributing.md, "Adding a scenario".
