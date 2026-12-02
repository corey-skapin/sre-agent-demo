### SQL: alert-driven investigation of a real lock timeout

Open [the SQL host]({{sqlMachineResourceIdUrl}}) and
[its existing alert]({{sqlAlertResourceIdUrl}}). Continue only after the Arc
repo's checks for the engine, normal Orders worker, rollback/cleanup and
telemetry pass.
The SQL and LOB warnings run **sequentially**, each in its own window
with cleanup verified. Do not trigger either during a navigation-only rehearsal.

Run the Arc repo's SQL incident helper (or ask your AI tool to).
It creates a real blocker/victim on one owned checkpoint row in
`ARCDEMO` / `ArcDemoOrders`, not the retired probe table.
The victim has a five-second lock timeout;
the blocker rolls back within the bounded window. Normal Orders work is preserved.
No service stop, artificial host load, corruption or SQL repair is part of it.

**Say:** "This is a real SQL lock timeout. The controlled transaction has already
rolled back by the time the alert may arrive. SRE investigates the recorded
SQL evidence and recommends checks."

Watch the Application signal from **{{sqlEventSource}}**:
**6201** records actual SQL error **1222** and blocking-session/wait evidence.
**6001** records recovery only after rollback, a successful probe and verified
owned-session cleanup. These are wrapper event IDs, not native MSSQLSERVER
event IDs. A lock timeout is [different from a deadlock](https://learn.microsoft.com/sql/relational-databases/errors-events/mssqlserver-1222-database-engine-error).

The existing SQL alert evaluates each minute across a fifteen-minute window.
It matches the exact host/source and detected SQL-error JSON, then sends through
the existing Action Group. Existing receivers may get fired/resolved messages;
ingestion, query and SRE usage can be incurred. Check those recipients and the
SQL rule's current firing/cooldown state before you run it. Never disable
cooldown to force a new thread.
The scanner also merges same-rule firings across seven days, independently of
the three-hour filter cooldown. Use an existing investigation for a walkthrough,
or use the
[fresh-run/reset procedure]({{lifecycleGuideUrl}}#reset-between-demo-runs).
Closing an alert/thread alone is not a documented reset.

Open the **actual automatically created** SQL investigation on
[{{agentName}}]({{agentUrl}}). Match alert ID, timestamp, host and `incidentId`.
Read the completed query/tool output: real 6201 error/session/wait rows,
matching 6001 recovery and the SQL host's CPU, memory and disk free-space
context. Missing recovery, missing counters or truncated output are evidence
gaps. Do not infer a current blocker, resource pressure, completion or a new
incident from a title or narrative alone.

**Say:** "The evidence identifies lock contention and its observed recovery.
SRE can recommend checking transaction duration and contention. Your team owns
any further SQL or Arc action."

If delivery stalls, the platform groups into an existing thread, a query fails
or recommendations never complete, record that exact outcome. Do not resend a
fault or a chat request to manufacture success. Alert state can remain fired
while the recovered event is still in the rule's lookback; check Monitor
condition separately from workflow/thread closure. Source setup does not prove
the automatic SQL investigation or fix the historical T11 RCA stall.
