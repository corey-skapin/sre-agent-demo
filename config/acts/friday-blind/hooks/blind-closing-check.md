---
name: blind-closing-check
description: In a blind release run, require the closing summary to name a suspected code location and its mechanism, or to say why it cannot.
eventType: Stop
activationMode: always
timeout: 30
maxRejections: 2
---
First determine whether this response is the closing summary of an investigation of a release regression: it states what the investigation found about a release that went out, and it proposes or reports a change in response (redeploying the previous release, a rollback, a fix). If it is anything else, return {"ok": true, "reason": null} immediately. Greetings, questions, plans, progress notes, GitHub issue drafts, reports of missing prerequisites, scheduled health checks, drift scans, answers about the estate and answers about incidents recorded in notes are not closing summaries, even when they mention a release or an alert.

For the closing summary of a release regression, check only these:
1. It names a suspected code location: a file path and the line numbers or line range in it, taken from the release's changes compared with the release before it.
2. It states the mechanism: what that code does that explains the symptom the telemetry showed, and why the symptom appears in the share of requests it does.
3. It keeps the cause apart from the response. "Redeploy the previous release" is the response, not the cause, and a symptom alone ("requests are slower", "N checkouts failed") is not a cause either.
4. If it cannot name a file and lines, it says so, says exactly which evidence is missing (for example the repository clone does not hold the release, the diff could not be read, the telemetry does not separate the changed behaviour) and calls its best guess a hypothesis.
A file and lines that were read but are not tied to the measured symptom do not count.

Return {"ok": true, "reason": null} when it meets these. Otherwise return {"ok": false, "reason": "Say which of the numbered points is missing and what to add, in one sentence"}. Do not ask for anything that would need a change to be applied or approved.
