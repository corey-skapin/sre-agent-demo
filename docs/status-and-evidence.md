# Status and evidence

What has been run live, what hasn't, and what the screenshots show. These results come
from earlier runs. They don't certify a newly built instance, so record current readiness
and incident evidence separately. Each demo page ends with its own "what is proven"
section with the numbers.

## Where each demo stands

| Demo | Status | What to say |
| --- | --- | --- |
| **T09 Container App** | Proven end to end | Alert to thread routing, SRE RCA, Review approval, SRE-executed repair, recovery and actual Monitor condition recovery |
| **T10 Arc server** | Diagnosis only | Live validated for SRE-assisted diagnosis and Arc Run Command viability. Autonomous repair is **not** demo-ready. The Review-mode repair is Act 6 |
| **T11 LOB app on Arc** | Signal and recovery proven; RCA not | Live validated for the app fault, the Log Analytics Event ID `4100`, the Azure Monitor alert, the SRE incident and a Run Command recovery you run yourself. In the latest run the agent's RCA stalled before its final output, so don't present T11 as a proven RCA or an autonomous repair. The sample is local; you can supply your own source repository and commit |
| **T12 Friday release** | Proven twice | Run live twice on 2026-11-11 against a `B1` web app in Australia Southeast. The package swap from a release URL, the cooldown switch, the Stop hook, the `deny` rules, the approved card running under the agent's identity and the Copilot hand-off all worked ([the numbers](t12-friday-release.md#what-is-proven-and-what-isnt)). Not yet shown live: the `-SwapRules` rule update and the skill's new limit on the issue body's size |
| **Acts 1, 3, 4** (`ASK`, `MEMORY`, `PROACTIVE`) | Proven once | Run live on 2026-11-11 on a from-zero build with the Arc estate parked. The seeded overview answered a new chat in 10 seconds with no tool calls; the agent wrote its own notes during a Friday release and two new chats cited that incident; all three scheduled tasks ran by hand to a useful report (the drift scan found the three drifts, and the deck downloaded as a valid six-slide `.pptx`). The platform starts a new scheduled task Active, so the apply now pauses each one. That pause-on-create path, and a schedule firing by itself, haven't been shown live. The Arc questions ran on 2026-11-12 ([Act 1](ask-anything.md#what-is-proven-and-what-isnt)) |
| **Act 6 server room** (`ARC`) | Proven once, with one fix untested live | Run live on 2026-11-12 on a from-zero build with the Arc estate awake. The alert fired 3 minutes 46 seconds after the fault and the Approve card was pending at 6 minutes 51 seconds. The card showed exactly the skill's Run Command, the repair ran under the agent's own identity and took the app from `CrashOnProcessing` to `Healthy` in 15 seconds, and the agent refused two requests to delete the server. The run needed a second click: the agent read the new run command too early, the platform held that read for authorization and the thread waited for a person. The skill now reads the list of run commands instead; that fix is tested offline and not yet shown live ([the numbers](arc-server-room.md#what-is-proven-and-what-is-not)) |
| **SQL lock timeout** | Rehearsed | See [earlier SQL and LOB rehearsals](sre-response-plan-automation.md#earlier-sql-and-lob-rehearsals) |

## Parking and waking

Hibernating (151 to 180 seconds) and a wake from the retained identity (289 seconds) were
proven live on 2026-11-05 with the same principal and grant IDs. What survives, what is
lost and the limits of that evidence are in
[the live lifecycle proof](sre-response-plan-automation.md#live-lifecycle-proof-2026-11-05).
A clean in-window T09 repair on a rebuilt agent is still unproven there. Residual Arc,
storage and monitoring charges remain until their own lifecycle actions, so parking is not
a zero-cost claim.

Removal ran live once on 2026-11-19: a full removal takes about 10 minutes and the default
deadline is 20 ([what that run showed](sre-response-plan-automation.md#live-removed-convergence-2026-11-19)).
Not yet shown live: removing a parent that still exists in the same run, removal while a
T12 workload still exists, and a rebuild from zero after a removal.

On 2026-11-23 a live agent answered the retired legacy handlers route with an HTML page
instead of JSON. The configuration adapter now treats that one reply as "no legacy
handlers" and still stops on any other non-JSON reply
([details](sre-response-plan-automation.md#maintaining-the-coupling-and-handling-service-changes)).

## Screenshots

These come from the first from-zero run of this layer on a demo estate (fictional
Contoso names, identifiers masked). In that run the app was repaired by hand before the
agent's approved change landed, so the report says a person fixed it first. The images
show what the agent presents, not a clean in-window repair.

![Incidents view listing one resolved Sev2 Azure Monitor incident and its response plan](images/sre-incidents.png)

**Incidents.** The Azure Monitor alert arrives as an incident and the matching Review
response plan picks it up.

![Triggers and response plans tab listing three Review-mode plans](images/sre-response-plans.png)

**Triggers and response plans.** The three Review-mode plans this layer configures (SQL
lock timeout, LOB app on Arc, Container App restarts), each routed from Azure Monitor at
Sev2.

![Incident thread showing the alert details and the agent's first read-only investigation steps](images/sre-thread-investigation.png)

**Investigation.** The agent starts from the alert and gathers read-only evidence
(revisions, replicas, logs, activity) in the incident thread. Read the command, not the
card title: these read-only commands carry titles such as "Scaling Azure resource".

![Incident thread showing an Updating Azure resource card with the proposed command, completed after approval](images/sre-thread-approval.png)

**Proposed change, awaiting approval, then applied.** A change to Azure appears as an
"Updating Azure resource" card with the exact command. In Review mode it runs only after
a person approves, and the agent then verifies the result. This capture was taken after
approval, so the card shows as completed.

![Incident thread showing the agent's RCA report with timeline, cause, impact and current state](images/sre-thread-rca.png)

**RCA report.** The agent closes with a report: timeline, cause, impact, current state and
evidence gaps.

## The Friday release, prove depth

Not run live yet. It is built and tested offline (the runner against mocked `az`, `gh`, `git` and
`node`, and against real `git`, `node` and the app repository's `bank.mjs` on local repositories
with a stand-in for `gh`), and its catalog state stays `to-build` until it runs live once. Record
here, with the date, what the live run measured: whether the agent's issue fit the size limit and
held no identifier, whether Copilot's pull request carried a test that failed on the bad build and
passed on the fix, how long `Check` took, whether CI needed approval, and whether the agent
proposed the second card only after you gave it the evidence. What is unproven is listed on
[the prove depth's page](friday-prove.md#what-is-proven-and-what-is-not).

## T13 cross-layer

**Built and tested offline only. Nothing has run live.** The Bicep compiles and its compiled
resource list and grants are pinned by tests, and the runner, the card check, the link toggle,
the readiness rows and the removal order run against a mocked Azure. No deployment, no
Prepare, no Start, no card, no recovery and no pull request has happened, and no time has
been measured: not the build, not the time to the card, not the recovery, not a DNS cache
delay, not the grant delay for its two scopes. The catalog keeps `to-build` until a live
window runs it once. What that window must check is
[listed on the page](t13-cross-layer.md#what-the-live-window-must-check).
