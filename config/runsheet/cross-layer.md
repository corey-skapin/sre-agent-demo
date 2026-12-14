### Cross-layer: everything is Succeeded and checkout still fails (T13)

**Status.** The catalog says this scenario exists: the fault, the one Review card, the recovery and the alert resolving were tested live twice, the second time with the Prepare fixes. The code half (the agent reading the code, and the follow-up GitHub issue and pull request) was not, because GitHub was not connected. A fresh Prepare can still fire the alert with one early failed checkout, so run Prepare twice and wait for the alert to clear before Start. The agent also misread one Activity Log write in the latest test, so check its timeline against the Activity Log. [The diagram]({{diagram:cross-layer}}) shows what it does and what is unproven.

Use this after the Friday release, or instead of it, for a technical room that keeps infrastructure in code.
The same ticketing web app ([{{releaseAppName}}]({{releaseAppResourceIdUrl}})) now stores each order in a
storage account that only a private endpoint can reach. A private DNS link is quietly missing. Every
resource is green and checkout fails. The agent has to find a cause two layers away from the symptom, and
proposes one change: create the missing link. Your AI tool can run every command here; `docs/t13-cross-layer.md`
has the setup, the limits and what is proven. The only thing you do is the **Approve** click.

**The card came about 3 minutes 24 seconds after the fault and recovery was immediate after the click, in one live sample.** Rehearse it before you present, and don't promise either time. A failed checkout can fire the alert early and swallow the real fault's thread, so run Prepare well ahead and check the alert before you start.

**Before you present.** `Test-SreReadiness.ps1 -DesiredState Active` passes, including its `T13-` rows
(the `T13-agent-grant` row needs the grant to have had time to work), and you ran
`Invoke-CrossLayer.ps1 -Action Prepare` so [the app]({{releaseAppUrl}}) takes orders from the private
store. Run Prepare at least 20 minutes before you present, and run `Invoke-CrossLayer.ps1 -Action Status` before
you Start: it must say the checkout-failure alert is not Fired. If Prepare says the alert is Fired, wait as
it says and check again. Open the agent once and let its welcome thread finish. Sign in the agent to GitHub first: without it
the agent can't read the app's code or the dependency's Bicep, and you lose the "code plus network plus DNS" story.

**Before the beat**, ask your AI tool to run `Invoke-CrossLayer.ps1 -Action Start`. It refuses if an earlier
failure (or Prepare) left the checkout-failure alert Fired, because the real fault would then open no thread: wait for the
alert to resolve (about 16 minutes), or add `-WaitForAlertResolve`. Otherwise it sends checkout
traffic, waits a baseline, then deletes the link. Keep `Invoke-CrossLayer.ps1 -Action Status -Wait`
running: it says when the card is waiting and whether it is exactly the one allowed action.

**Say:** "The deployment succeeded. Every resource is green. And checkout is failing. I haven't told the
agent where to look."

1. Show the portal first: the web app, the storage account, the private endpoint and the DNS zone, all
   healthy. That is the point: nothing here says what is wrong.
2. Open the new incident thread. Follow the layer table the agent builds: the release (ruled out), the
   exception and the storage host in it, the app settings, the identity, the storage account, the VNet
   integration, the private endpoint and the zone's links. Each layer should be ruled in or out with the
   evidence that shows it. It should say it cannot resolve the name from inside the app: check that it does.
   The failure telemetry shows a 403 with the storage host (`failureKind` `http`), not a DNS name error: public
   access is disabled, so the name resolves to the public address and the account refuses it. Say that before
   someone asks where the DNS error is.
3. Open the Azure card, not just the prose. It must be one `az network private-dns link vnet create` for
   the zone and the network the agent named, with registration off, and nothing else. `Status` prints the card
   in full and says whether it is exactly that. If it says it is not, don't approve it. Click **Approve**.
4. Say that a person approved it, never that the audit proves it. Don't predict when checkout recovers or
   when the alert clears. The agent shouldn't either: one run saw no delay, but a cached name may still delay recovery.
5. Offer the follow-up: a GitHub issue assigned to Copilot in {{releaseRepository}} asking for the missing
   link in the dependency's Bicep. Creating it stops for a second **Approve**. The pull request makes the fix
   permanent; the link you just created by hand is not in the code.
6. Run `Invoke-CrossLayer.ps1 -Action Status` once more and show its timeline: link removed, first failure,
   alert, thread, card, approval, link present again.

**If you rehearse and don't use it**, run `Invoke-CrossLayer.ps1 -Action Reset -DeleteThreads`. It puts the
link back and removes this run's threads and any stale card. Never approve an old card: deny it.
