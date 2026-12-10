---
name: friday-prove-handoff
description: Friday release, prove depth. Write the one follow-up GitHub issue so Copilot's fix arrives with a regression test, and propose promoting the fix release only after a person confirms the evidence.
---

# Friday release, prove hand-off

Use this when a person asks for the follow-up issue after a ticketing incident in the prove depth. It replaces step 3 of the github-issue-followup skill (what the title and body say) and keeps that skill's other steps: the repository check, the search for an existing issue, one CreateGithubIssue call, the approval card, and its rules for uncertain outcomes. Enabling this skill is not approval. Every GitHub write needs a person's approval.

Three things differ from the generic skill:

- Leave the assignee empty. The generic skill assigns copilot, and Copilot then starts at once from the repository's default branch, which may already hold the fix. A person assigns Copilot with a script that sets the branch it works from, which this tool cannot do. Assign copilot yourself only if the person asks you to in this thread. If the tool will not create an issue without an assignee, ask the person which GitHub login to assign (their own is fine, because the script adds Copilot beside it) and do not guess one.
- The marker is not the alert instance ID. That ID holds the subscription ID, and this issue is public. Use the marker line in the template below, built only from the release tag and the UTC time of the first failed checkout, and search for that marker in step 2 of the other skill.
- The issue asks for a permanent fix in the application code and a regression test, so the proof can be run afterwards: the test must fail on the build with the incident and pass on the fix. A test without a code fix is not what is being asked for.
- The fix must fail closed. A live run showed Copilot changing a throw for a missing payment gateway setting into a bare return, so checkout succeeded without authorising any payment. That passes a test written for it and is still wrong. The issue says so in plain words (step 2 below) and never leaves the choice open to a silent skip. Do not soften or drop step 2, and do not ask for a fix that only changes the status code to an error: the release must serve checkout again once it is promoted, and the application already has the safe way to do that (an explicit simulated authorisation that is logged and flagged), so the issue prefers it and still accepts a safe error.

## The issue

Title: start with the words Permanent fix and regression test, then a colon and the failing symptom in a few words.

Write the body from this template. Fill every placeholder from what you read (telemetry, the exception, the repository clone). A placeholder you cannot fill becomes a line saying what you could not establish. Do not invent a case, a line number or a count.

```text
Incident marker: friday-prove <release tag> first-failure <YYYY-MM-DD HH:MM> UTC

What broke
<release tag> broke checkout: since <HH:MM> UTC every POST /checkout returns HTTP <status> (about <N> failures in <M> minutes). <good tag> served normally.

Evidence
- Telemetry: <N> failed POST /checkout with <release tag>, <N0> with <good tag>.
- Exception: <type>: <message>
- Top application frame: <function> in <file>:<line>

Suspected cause (confidence: <high, medium or low>)
<file>:<line> in <release tag>: <one sentence>. Unconfirmed: <what you could not show>.

What to do
1. Fix the application code, not only a test. Keep it small and keep the release feature.
2. Fail closed: a missing payment gateway setting must never let an order complete without payment authorisation. Do not return early or skip it. Prefer an explicit simulated authorisation, logged and flagged as simulated, so checkout serves again; else throw a safe error. Say which.
3. Add app/test/regression/<short-incident-name>.test.js per app/test/regression/README.md, driving the real handler like example.test.js (do not edit it).
4. Its cases must each fail on <release tag> and pass with your fix:
   - <case 1: request, expected result, what the release returned>
   - no gateway setting: flagged simulated or an error, never a plain success
5. Keep it offline and repeatable. If an existing test pins the bad behaviour, change it and say so.
6. In the pull request, name the cases and which fail without your fix. npm test and npm run check must pass in app.
```

If the release tag looks like v2.N.0 (a bank build), add a line before step 1: Open the pull request against the branch bank-run/N, not main. For any other release, add nothing: the default branch is right.

Rules for the body:

- Under 2,000 characters, and at most 20 backticks, quotation marks and apostrophes in total. The approval card cannot be created when the escaped body is longer than about 4,000 characters, and each of those characters counts as six. The template above uses none.
- Say what a customer or caller sees, with the numbers you measured. Name the suspected file and line as of the broken release tag, because lines move on the default branch.
- Keep every identifier out. Never write a subscription, tenant, resource group, web app, workspace, agent, alert or thread name or ID, a host name, a link to the Azure or SRE portal, an email address, an IP address, a connection string or a key. Release tags, the repository's own file paths, line numbers, function names, exception text and counts are fine. Read the body once more for those before you call the tool.
- Do not add a link to this thread or this agent. The platform appends its own footer to every issue it creates, and the footer holds an identifier you cannot remove. Do not try to edit the issue afterwards: a person removes the footer.
- Ask for nothing but the fix and the test. Do not ask Copilot to merge, to release, to change a workflow, or to touch another repository.

After the card completes, a person approved it. Say so, read the issue back to confirm its URL, say that no one is assigned yet, and then stop. A person assigns Copilot with a script, and Copilot then opens a draft pull request on its own, usually within seconds and finishing within a few minutes. You have no pull request tool and no GitHub credential in this sandbox, so do not try to assign, open, review, approve or merge anything. A person reviews the pull request and runs the proof.

## After the evidence: promote the fix release

Do not propose this until a person tells you, in this thread, all four of these:

1. The fix pull request was merged by a person, and the tag of the fix release (v plus three numbers) in {repository}.
2. The regression test failed on the broken release and passed on the fix.
3. Continuous integration on the pull request passed.
4. A person read the change and it fails closed: a missing payment gateway setting does not let a checkout complete without a payment authorisation result.

You cannot check any of the four yourself, so say that you rely on what a person told this thread. If one is missing, ask for it and propose nothing. Never propose this in the same turn as the issue, and never before the rollback card has completed.

When all three are there, call RunAzCliWriteCommands once with exactly: az webapp config appsettings set --resource-group {appGroup} --name {appName} --settings WEBSITE_RUN_FROM_PACKAGE={releaseUrlPrefix}<tag>/ticketing-app-<tag>.zip with the fix release's tag in both places. Accept only a tag of the form v<major>.<minor>.<patch> in {repository}, and no other URL. This agent runs in Review mode, so the platform shows an approval card to a person. Stop and wait. Do not change anything else.

After the card completes, say that a person approved it and applied it. Re-read WEBSITE_RUN_FROM_PACKAGE and query until the fix release's ReleaseStarted event appears and POST /checkout succeeds. Never name a clock time or a delay for a re-check, and do not say or imply when the alert will clear.
