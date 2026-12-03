## {{n:step-optional}}. Optional: one live incident

Skip this step unless you want to run one live Container App incident. Your AI
tool can run the [existing T09 procedure]({{incidentGuideUrl}}) for you.
You approve only the current run's exact reset card; the
[click path to that card]({{incidentGuideUrl}}#7-approve-the-governed-fix) is in the
incident runbook.
If you reset the app yourself instead, don't approve the old card afterwards (deny
it or leave it alone). The card appears about 7 to 10
minutes after the fault, so fire it about 10 minutes before this beat. Say that a
person approved it, never that the audit proves it (see **Approval provenance**
under **Live faults**).

After execution, verify the false fault flag, serving revision and HTTP 200.
Check the alert's Monitor condition separately from its workflow status.
Describe a manual reset as a manual reset, not agent repair, if you needed one.
