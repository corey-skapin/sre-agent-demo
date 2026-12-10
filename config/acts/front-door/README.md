Slot folder for the front-door scenario (FRONTDOOR). Built and tested offline. The trigger and four of the five classifications have run live; the hostile ticket never reached the agent and write-back to the ticket is not possible, so a person posts the draft (docs/front-door.md).

- `agents/front-door.md`: the agent a GitHub Connector Trigger starts. Read-only tools: no GitHub tool and no write tool.
- `skills/front-door-triage.md`: the five classes, the untrusted-input rule and the closing format.
- `tickets/*.md`: the five prepared tickets, public and fictional. Front matter `id`, `title` and `expect`; `{ticket:ID}` in a body becomes `#NUMBER` of an earlier ticket.
- `tickets/variants/*.md`: other versions of the hostile ticket, with their own ids, made with `Invoke-FrontDoor.ps1 -Action Start -Create -Variant`. They are not part of the five.

There is no `instructions.txt` and no `tool-policy.json`: nothing is added to the main agent (it cannot comment on an issue), and the T12 `*Github*` ask rule already covers every GitHub write. Shared code picks up `skills` and `agents` with no edit to a central list; `tickets` is read only by
`scripts/Invoke-FrontDoor.ps1`. The rules are in docs/contributing.md, "Adding a scenario".
