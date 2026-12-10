Slot folder for the Friday release prove depth (sre.fridayDepth prove).

- `skills/friday-prove-handoff.md` is the issue body template that asks Copilot for a permanent code fix that fails closed (a missing payment gateway setting must never let an order complete without payment authorisation) with a regression test that asserts it, the rule that the agent leaves the issue unassigned (a person assigns Copilot with `Invoke-FridayProve.ps1 -Action Assign`, which sets the branch Copilot works from), and the rule for the second approval card (promoting the fix release). It sits beside the github-issue-followup skill and keeps its steps.
- `instructions.txt` is appended to the Friday release handler's instructions.

There is no tool-policy.json: the GitHub `ask` rules in config/t12/tool-policy.json already cover every GitHub write, and nothing here relaxes them.
The rules are in docs/contributing.md, "Adding a scenario". The depth's page is docs/friday-prove.md.
