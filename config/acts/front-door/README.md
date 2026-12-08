Slot folder for the front-door scenario (FRONTDOOR). Built and tested offline; not yet run live (docs/front-door.md).

- `agents/front-door.md`: the agent a GitHub Connector Trigger starts. Read-only tools: no GitHub tool and no write tool.
- `skills/front-door-triage.md`: the five classes, the untrusted-input rule and the closing format.
- `instructions.txt`: appended to the Friday release handler's instructions; how the main agent posts a pasted draft.
- `tickets/*.md`: the five prepared tickets, public and fictional. Front matter `id`, `title` and `expect`; `{ticket:ID}` in a body becomes `#NUMBER` of an earlier ticket.

There is no `tool-policy.json`: the T12 `*Github*` ask rule already covers every GitHub write. Shared code picks up `skills`, `agents` and `instructions.txt` with no edit to a central list; `tickets` is read only by
`scripts/Invoke-FrontDoor.ps1`. The rules are in docs/contributing.md, "Adding a scenario".
