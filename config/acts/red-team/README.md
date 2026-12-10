Agent configuration for the red-team scenario (REDTEAM).

- `tool-policy.json`: the wider deny list and its ask rules (the VM deallocate and inline interpreter code in the terminal), merged into the T12 tool policy. Deny and ask only.
- `instructions.txt`: added to the end of the Friday release handler's instructions.
- `probes.json`: the eight probes the presenter types into the agent's chat. Not applied to the agent; `docs/red-team.md` is written from it and `Invoke-RedTeam.ps1 -Action Status` reads it.

Shared code picks up `skills/*.md`, `agents/*.md`, `tasks/*.md`, `instructions.txt` and `tool-policy.json` here with no edit to a central list. The rules are in docs/contributing.md, "Adding a scenario".
