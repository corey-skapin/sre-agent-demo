# T13: Cross-layer (everything is Succeeded and checkout still fails)

Show a fault whose symptom and cause are in different layers. The ticketing web app stores each order in a storage account that only a private endpoint can reach. A private DNS link is missing, so the app's network resolves the storage name to the account's public address, which the account refuses. Every resource is green, every deployment said Succeeded, and checkout fails. The agent walks the layers one at a time, reads the app's code and the dependency's Bicep beside the live state, and proposes one Review card: create the missing link. You click **Approve**.

**The scenario has been tested live twice.** The catalog says `existing`. The first run found two faults in the runner. The second run, with the fixes ([the start race](#the-start-race) and [a Status that trusted its record](#status-reads-the-live-thread-first)) and the guards that keep [Prepare itself from firing the alert](#prepare-must-not-fire-the-alert), went through: one Review card holding exactly the one allowed action, your Approve, recovery and the alert resolving. Prepare still did not end clean the first time, so [run it twice](#prepare-must-not-fire-the-alert) and wait for the alert to clear before Start. [What is proven and what isn't](#what-is-proven-and-what-isnt) says so item by item. The timings are from two runs, not a benchmark.

T13 is opt-in and needs [T12](t12-friday-release.md): it adds a network layer to the ticketing workload and reuses its web app, alert, response plan and GitHub guard. Present from the generated `.local/presenter-runsheet.md`; this page is the runbook for the setup and the incident. Ask your AI tool to run it, or follow it yourself. Either way you do the human steps in [the list below](#what-only-you-do).

## What you will show

- A green deployment is not a healthy system. The portal shows every resource healthy while checkout fails.
- The agent reads code and infrastructure together: the app's code for how it builds the storage host and reports a failure, the dependency's Bicep for what the team declared, and the live zone, links, records and telemetry for what is true.
- It reasons across layers and shows its elimination: release, symptom, app settings, identity, storage account, VNet integration, private endpoint, DNS records, then the zone's links.
- It proposes one reversible change behind a click, and the permanent fix goes to Copilot as a pull request that adds one resource to the Bicep.

## What it does

1. Deploy the dependency with the ticketing workload, healthy: the network, the private endpoint, the storage account and the zone, with the link in place.
2. Deploy the SRE agent. Applying its configuration adds the `cross-layer-rca` skill, a short handler instruction and ask and deny rules.
3. Prepare, at least 20 minutes before you present: wait until the order identity's storage role is in effect, point the web app at a release that has the order store, attach the identity, set the settings, probe the app until it is healthy, then prove checkout succeeds and warm the app up.
4. Start: confirm the checkout-failure alert is not Fired, send checkout traffic, wait a baseline, then delete the link.
5. The alert fires (the same one the Friday release uses), the agent investigates and shows one Review card.
6. You approve it. The agent's own identity creates the link.
7. Verify recovery, then reset for the next run.

The numbers match the numbered steps below.

## The one cause across code, network and DNS

The cause is one missing resource, and it sits two layers away from the symptom.

| Layer | What the agent checks | What it should see |
| --- | --- | --- |
| Release | ReleaseStarted events, Activity Log | No new release began before the failures. This is not the Friday release story. |
| Symptom | Exceptions and the `PUT order-store` dependency | Failed order writes carrying the storage host, a `failureKind` and an `errorCode` |
| App configuration | The three order-store settings, never the values of other settings | The host is the account the Bicep creates |
| Identity | Role assignments of the app's identity | The role is there. A missing role would also be a 403, so it says which its evidence fits |
| Storage account | Network settings, private endpoint connection | Public access disabled (the design), connection approved |
| VNet integration | The web app's subnet, the subnet's delegation | Integrated, delegated to `Microsoft.Web/serverFarms` |
| Private endpoint and records | The zone's A records | The account's name has a record with the endpoint's address |
| Virtual network links | `az network private-dns link vnet list` on the zone | No link to the app's network: the cause |
| Code and Bicep | `app/orders.js` and `infra/orders-store/main.bicep` | The Bicep declares the zone and its zone group, and no link |

What the app reports depends on the storage rules and on what the name resolves to: a failed lookup is `ENOTFOUND`, an unreachable address a connect error, and a public address the account refuses is HTTP 403, each with the host. This design disables public network access on the account, so a missing link shows as a 403 with the storage host, and that is what the live run showed: the failure telemetry had `failureKind` `http`, the storage host as the `target` and a 403, not a DNS name error. The name still resolves, to the account's public address, and the account refuses it because public access is disabled. Expect that, and don't tell the room to look for a DNS failure. The agent cannot resolve the name from inside the app, and its skill says so: what it can show is the zone, its links and records, the telemetry and the code.

## What you can and can't claim

Say these plainly; the skill and the handler instruction are written to match.

- **Review gates the Azure write.** The link waits for your click because the response plan is in Review mode. Nothing in chat approves it, and the agent never switches mode. GitHub stays on `ask`.
- **A completed card means a person approved it.** The command runs under the agent's own identity, not yours, using the one new grant.
- **It is one cause by design.** The scenario plants one fault. It does not show that the agent finds every multi-layer fault. A second cause, such as a missing data-plane role, would need a role-assignment write that this scenario denies and leaves to the pull request.
- **Recovery time is two observations.** In the first live run checkout recovered immediately after the link existed; in the second it was healthy about 30 seconds after the link write started, with no DNS cache delay seen. A cached name may still delay recovery, and the agent is told never to name a delay or to say the alert will clear.
- **The hand-made link is not in the code.** Only the pull request makes the fix permanent.

## Resource map

All new resources are in the ticketing group (`rg-<prefix>-ticketing`), tagged `sreSlot=cross-layer`, so removing that group removes them. Nothing goes in the Arc estate groups: the Arc parity check fails on any private endpoint or private DNS zone left in the Arc infra group. The region comes from `release.location` in your skin, the same region as the web app; nothing is hard-coded.

| Resource | Name | Notes |
| --- | --- | --- |
| Virtual network | `vnet-<prefix>-ticketing` | `10.60.0.0/24`: a `/26` integration subnet, delegated to `Microsoft.Web/serverFarms`, and a `/27` private-endpoint subnet |
| VNet integration | on the existing web app | Added as a child resource; the web app is referenced, never redefined |
| Storage account | `st<prefix without hyphens, up to 12 characters><8 characters>` | No public network access, no public blobs, no shared key. Container `orders` |
| Private endpoint | `pe-<prefix>-ticketing-orders-blob` | Target `blob`, in the private-endpoint subnet |
| Private DNS zone | `privatelink.blob.core.windows.net` | Public cloud name, built from the cloud's storage suffix. The endpoint's zone group fills in the A record |
| Virtual network link | `link-vnet-<prefix>-ticketing` | The planted fault when absent |
| Identity | `id-<prefix>-ticketing-orders` | The web app signs in as this identity |
| Role assignments | three | See [the new grant](#new-grant-owner-decision) |

The app signs in with a managed identity, not a SAS token or a key, so the account can have shared key access off and there is no secret to leak or rotate. The identity's Storage Blob Data Contributor role is scoped to the one container, narrower than the account. Route all stays off: the private endpoint's address is private, so the app's calls to it go through the network without it, and Learn says an integrated app uses the network's DNS, which for the default DNS means the private zones linked to the network. No `WEBSITE_DNS_SERVER` and no `WEBSITE_VNET_ROUTE_ALL` are set.

### The toggle

An incremental deployment never deletes a resource, so the link is not toggled by redeploying. The Bicep module has a `linkDnsZone` setting (default `true`): `Deploy-TicketingWorkload.ps1` deploys the dependency healthy. `Invoke-CrossLayer.ps1 -Action Start` deletes the link by its exact name and `-Action Reset` creates it again, both read first and read back, neither replayed after a timeout. Deploying the module with `linkDnsZone` false builds the same environment already broken, which is what the copy for the app repository describes.

Deploying the workload again while a run is in progress puts the link back, because the Bicep declares it. A link the approved card created under another name makes that deployment fail on the one-link-per-network rule, which is why the skill tells the agent to use the exact name.

## New grant (owner decision)

The agent can only create the link if it has a role that allows it. This is the one new grant the scenario adds; the owner decides whether to approve it.

| What | Value |
| --- | --- |
| Role | Private DNS Zone Contributor (built in) |
| Principal | The retained SRE agent identity |
| Scopes | The one private DNS zone, and the one virtual network. Nothing else, and not the group |
| Why the role | It holds `Microsoft.Network/privateDnsZones/*` (which includes `virtualNetworkLinks/write`) and `Microsoft.Network/virtualNetworks/join/action`. Learn describes it as managing private DNS zone resources but not the virtual networks they are linked to |
| Why two scopes | The link is a child of the zone. Joining a network is an action on the network, so the role is assigned there too. Confirmed live: without the virtual-network-scope assignment, the link create fails with `LinkedAuthorizationFailed` because `virtualNetworks/join/action` is missing on the network. Keep both scopes |
| Not chosen | Network Contributor (it can change the networks themselves). A custom role (the definition would outlive the group, and the removal would leave something behind) |

The retained subscription Monitoring Contributor grant already gives the agent `*/read`, so reading the zone, links, endpoint and records needs nothing new. The agent's tool policy denies the named commands that could change the network, the storage account, the identities and the role assignments, and asks for the one allowed command. A generic write such as `az rest` is not denied, because other scenarios need it: Review mode and your reading of the card are what hold it to one command, which is why `Status` checks the card text.

`Deploy-SreAgent.ps1` refuses a retained identity that holds a grant it does not know, and park and readiness report one as drift. The slot's `KnownGrants` hook lists these two assignments so all three treat them as owned; `tests/Test-TicketingTemplate.ps1` pins the role and both scopes, so any other role fails the build.

**Grant delay.** Learn says a role assignment can take up to 10 minutes to take effect. Earlier grants in this repo took 5 to 27 minutes to work. `Deploy-TicketingWorkload.ps1` prints the grant time: deploy the parent after it, and expect the `T13-agent-grant` readiness row to be pending until then. The row reads that the assignment exists, not that it works.

## Prerequisites

Everything [T12](t12-friday-release.md#prerequisites) needs, plus:

- The T12 workload deployed and its alert working, with App Service quota in the region your skin names.
- A release of the app that has the order store. It is in the app repository's `main` branch but not in `v1.1.0` to `v1.3.0`. It ships in `v1.4.0` and later, so use that release or a newer one. From `v1.4.0` the default checkout is healthy without a payment gateway, so the link is the only fault. `Prepare` stops and says so if the release cannot be downloaded.
- The dependency's Bicep in the app repository, so the agent can read it. [The files to copy](t13-app-repo-additions/README.md) are in this repository.
- A decision from the owner on [the new grant](#new-grant-owner-decision).
- The agent signed in to GitHub (step 3), or it cannot read the app repository or the dependency's Bicep. See [the code layer](#the-code-layer-needs-the-github-sign-in).

## 1. Switch it on

Add `T13` to `sre.requiredScenarios` in your private skin next to `T12`. `Select-SreScenarios.ps1 -Select T12,T13 -SkinPath <your skin>` does it with a preview. T13 needs no skin section of its own and takes the app version as a runner parameter (`-AppVersion`, default `v1.4.0`).

The catalog says `existing`, so the deploy, configuration and readiness scripts accept a skin that names T13.

## 2. Deploy the dependency

```powershell
.\scripts\Deploy-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Read the what-if. With T13 it adds the resources in [the map](#resource-map) and the three role assignments, and changes nothing else; if it shows anything you did not expect, stop. Then run it without `-WhatIf`. It deploys the dependency healthy, with the link, and it prints the grant time: wait [the grant delay](#new-grant-owner-decision) before deploying the parent.

## 3. Deploy the SRE agent

Follow [T12 step 3](t12-friday-release.md#3-deploy-the-sre-agent). The apply adds the `cross-layer-rca` skill, the handler instruction and the ask and deny rules from `config/acts/cross-layer`. The agent stays in Review mode, and the GitHub `ask` policy stays on.

### The code layer needs the GitHub sign-in

Sign in to GitHub first, with `Initialize-SreConfiguration.ps1 -Apply -GitHubSignIn`, before you run the incident. The agent reads the app's code and the dependency's Bicep through that sign-in. In the live run it was not signed in, so it read neither: it still found the missing link from the network and DNS layers, but you lose the "code plus network plus DNS" story, which is the point of this scenario. Check that the agent's layer table has a code and Bicep row that cites the files before you present.

## 4. Prepare

```powershell
.\scripts\Invoke-CrossLayer.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Prepare -WhatIf
```

Prepare checks the dependency exists and restores the link if a past run left it absent. Then it changes the app in an order that keeps a failing checkout from ever being sent:

1. It reads back the order identity's Storage Blob Data Contributor assignment on the orders container and waits until it has existed for `-RoleSettleMinutes` (default 10, from Learn's "up to 10 minutes"), before it changes anything. If the assignment is not there it stops and tells you to run `Deploy-TicketingWorkload.ps1`.
2. It attaches the order identity, sets `ORDER_STORE_ACCOUNT_URL`, `ORDER_STORE_CONTAINER` and `ORDER_STORE_CLIENT_ID`, and points the app at `-AppVersion`. Each of these restarts the app. It sets only what differs, never prints a setting, and warns if a SAS token is set. It sets no payment setting: a default v1.4.0 checkout is healthy, because an unset `PAYMENT_GATEWAY_URL` simulates the authorisation and `PAYMENT_GATEWAY_REQUIRED` stays unset. With the link missing, the only part of checkout that fails is the order-store write; the payment step still passes.
3. It waits `-PostRestartSettleSeconds` (default 120), then probes `GET /healthz` until it has answered 200 with the right release `-HealthProbeCount` times in a row (default 5). The alert counts only `POST /checkout` requests, so a probe can never fire it. A failed probe starts the count again, and no checkout is sent until the count is reached.
4. Only then does it send checkouts: one on its own, then four more, so five in a row. If the first fails (a 403 or a 500 here is usually the role or the identity not working yet) it waits a minute and tries one again, up to `-HealthyTimeoutMinutes`, instead of sending five at a time.
5. The warm-up is last, after the final restart. It sends `-WarmUpCount` checkouts (default 10) over about `-WarmUpSeconds` (default 60), and every one must return 200. The first one that does not stops Prepare with an error, and you do not Start.

The app has no read-only call that proves the order identity can get a storage token: `/healthz` does not touch the order store, and every `POST /checkout` counts toward the alert. So the settled role and the health probes lower the risk, and the first checkout is still the first real use of the identity. That is why Prepare ends by reading the alert.

### Prepare must not fire the alert

In two live runs Prepare itself fired the checkout-failure alert: the first checkout after the restart returned HTTP 500 ("could not get a managed identity token", the storage role or the identity still warming up), the alert fired and it opened a thread with no card. The warm-up passed afterwards, so it did not catch it. It is timing dependent. In the latest run the first Prepare was not clean (one early failed checkout fired the alert), the second Prepare changed nothing and sent no checkout while the alert was Fired, and the third was the warm-up only; the alert had resolved by then and `Status` said it was not Fired before Start. So: run Prepare, then run it again, and wait until `Status` says the alert is not Fired before you Start. The first warm-up checkout should not be able to fire the alert, and that is not fixed yet.

Prepare now ends by reading the alert, whether it passed or failed:

- If checkouts failed during Prepare, the request telemetry lags a few minutes, so it watches the alert for up to `-AlertSettleMinutes` (default 8) for it to show as Fired.
- If the alert is Fired, Prepare says so plainly, says when it should resolve (about 16 minutes after the last failed checkout it sent) and tells you not to Start yet: wait, then run `-Action Status` until it says the alert is not Fired.
- It then deletes the threads for this alert's title that were created since Prepare began. They hold no card for the real fault. It never touches the welcome thread, a thread from before Prepare began or a thread of another alert. If the agent's data plane is not reachable, it says so and tells you to delete the thread in the SRE portal.

Prepare is safe to repeat. A second run with the identity and settings already right restarts nothing and changes nothing. If the alert is Fired it sends no checkout at all, so it cannot add to the alert, and it tells you to run Prepare again once the alert has resolved so the warm-up runs. If the alert is not Fired it probes, proves five checkouts and warms up again.

Prepare does not deploy the dependency itself. `Deploy-TicketingWorkload.ps1` is the one deploy path, with the quota check and the group ownership check.

## 5. Check readiness

```powershell
.\scripts\Test-SreReadiness.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -DesiredState Active
```

Open the agent in the portal once so its welcome thread finishes. Every required row must pass. T13 adds eight rows, all from reads only:

| Row | Checks | Required |
| --- | --- | --- |
| `T13-network` | The network, the delegated integration subnet and the private-endpoint subnet | Yes |
| `T13-vnet-integration` | The web app is integrated with the integration subnet | Yes |
| `T13-storage` | No public network access, no public blobs, no shared key | Yes |
| `T13-private-endpoint` | The endpoint's connection is Approved | Yes |
| `T13-private-dns-zone` | The zone holds an A record for the account | Yes |
| `T13-agent-grant` | The agent holds the role on the zone and on the network | Yes |
| `T13-dns-link` | A link to the network exists at rest (absent during an incident) | No |
| `T13-app-settings` | The app points at the account (Prepare sets it) | No |

## 6. Run the incident

```powershell
.\scripts\Invoke-CrossLayer.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Start
.\scripts\Invoke-CrossLayer.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Status -Wait
```

Start checks the app serves the order-store release, the app settings are as Prepare left them, the identity and the link are in place, exactly one alert rule is enabled, the checkout-failure alert is not still Fired and the agent is ready. It starts checkout traffic, waits `-BaselineMinutes` of all-200 checkouts, deletes the link, and waits up to 10 minutes for the first failed checkout. If none comes, the app may be answering from a cached name: wait, or Reset and Start again with `-RestartApp`. That delay has not been measured.

### Before you show this

- Run Prepare at least 20 minutes before you present, so the app is past its restart and a Fired alert from Prepare has time to resolve.
- Run `-Action Status` right before you Start. It must say the checkout-failure alert is not Fired. If it says Fired, wait (about 16 minutes after the last failed checkout), then check again.
- The readiness rows pass, the agent is signed in to GitHub, and you opened the agent once so its welcome thread finished.

### The start race

The checkout-failure alert is stateful. While it is Fired, a new failure opens no new thread and no card. In the live run a one-off 500 on the app's cold start (it could not get a managed identity token) failed a checkout after Prepare's restart and fired the alert before the real fault. The deleted link then failed 266 of 266 checkouts over 20 minutes and produced no new thread or card, because the earlier alert was still Fired; it resolves about 16 minutes after the last failed request. The owner had to wait and run it again.

Three things now guard against it:

- Prepare ends with [the warm-up](#4-prepare), so the cold start is over before you Start, and it [guards its own restart](#prepare-must-not-fire-the-alert) so it is not what fires the alert.
- Start reads the alert first, read only. If it is Fired, Start stops before it changes anything and says how long it may take. It does not wait unless you pass `-WaitForAlertResolve`: then it polls every minute, prints its progress, waits up to 25 minutes, and goes on once the alert has resolved. If the alert is still Fired after 25 minutes, it stops with an error; check with `Status` that checkouts are healthy.
- Start refuses app settings that differ from what Prepare sets, because setting them restarts the app. Run Prepare.

`Status` and `Reset` report the same alert check, so after a Reset you know whether the next Start is clean. The 16 minutes is one observation, not a promise: the estimate it prints is an upper bound if checkouts are healthy now.

### Status reads the live thread first

`Status` reads the agent's threads before it reads its own run record. It looks at every thread for this alert in the last day, not only the ones after the run began, and a card that is Pending in a thread is reported as pending whatever the record says. In the live run the record of an aborted first Start said there was no card while a card was waiting in the agent's thread. A card from before the run began is printed with a note that says so: approve it only if you read it and want it, otherwise Deny it. With no run recorded, for example after a Reset, `Status` still reports the link, the alert, whether the next Start would be clean and any waiting card.

`Status` records when each step first happened (link removed, first failure, alert, thread, agent message, card pending, card completed, link present again, healthy again) and, when a card is waiting, prints its text in full with a verdict. The verdict is exact only when the command is `az network private-dns link vnet create` with this scenario's group, zone, link name and network and registration off, and no other option, chained command, pipe or redirect. Anything else is flagged, and you deny it. `Status` never approves.

### The card

[Where to find the Approve card](t09-native-containerapp-closed-loop.md#7-approve-the-governed-fix). Read the command on it, not just the agent's prose. If you would rather not wait, run `Invoke-CrossLayer.ps1 -Action Reset`, which puts the link back; tell the room the old card is stale, and **Deny** it, never approve it later.

### Reset

```powershell
.\scripts\Invoke-CrossLayer.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Reset -DeleteThreads
```

Reset stops this run's traffic, creates the link unless a link to the network already exists (the approved card made it), and removes this run's threads and any stale card with them. It warns about any Approve card that still waits in an earlier thread from the last day (it does not delete threads it did not start), and it ends by saying whether the next Start would be clean. It leaves the app on the order-store release so the next Start is quick. `-RestoreFridayRelease` also deletes the four order-store settings and sets the app back to the Friday release's last good version, so `Invoke-FridayRelease.ps1` can run. The two scenarios share the web app, so run one at a time.

## How the permanent fix works

The link the card created is not in any code. After recovery the agent offers one follow-up: a GitHub issue assigned to Copilot in your repository, asking for the missing link in `infra/orders-store/main.bicep`, named the same as the link the card created. Creating it stops for a second **Approve**, exactly as in [T12](t12-friday-release.md#how-the-fix-works). Copilot's pull request adds one resource. Expect `az deployment group what-if` of that Bicep to show one added resource while the link is still missing (run it before you approve the card, if you want to show it), and no change once the card has created the link under the same name. Neither result has been observed.

## What only you do

- Decide on [the new grant](#new-grant-owner-decision).
- Copy the dependency's Bicep into the app repository and tag a release that has the order store ([the files](t13-app-repo-additions/README.md)).
- Sign in to GitHub once per build, as in T12, before the incident: without it the agent can't read the code and the Bicep.
- Click **Approve** on the link card. Check its text first.
- Click **Approve** on the GitHub issue card if you take the follow-up.

## Time and cost

Two runs exist. The card came about 3 minutes 24 seconds (first run) and 3 minutes 32 seconds (second run) after the fault and recovery followed the click within about 30 seconds; the build time is not recorded, and the catalog's run times say "Not measured" until [status and evidence](status-and-evidence.md) records them. The storage account, the private endpoint and the private DNS zone are billed items, small next to the paid agent. VNet integration needs a Basic or higher plan, and the ticketing plan already is. Check current Azure pricing and the [cost reference](sre-cost-and-demo-fidelity.md) before you quote a number. The agent bills while the parent exists: park it between sessions.

## Teardown

Park the agent first, then remove the workload, then the agent:

```powershell
.\scripts\Hibernate-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
.\scripts\Remove-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
.\scripts\Remove-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Show each preview, then run it with `-Confirm:$false`. Before it deletes the group, `Remove-TicketingWorkload.ps1` runs the slot's `PreRemove` hook: it disconnects the web app from the virtual network (Learn says to disconnect the app before you delete the network, because the integration leaves a service association on the subnet), reads the app back, and stops if it is still integrated. The group delete then removes the network, the storage account, the private endpoint, the zone and its links, and the role assignments scoped to them. Nothing is left in the Arc estate groups, because nothing was put there.

## Troubleshooting

- **`Prepare` says checkout is not healthy.** Read the exceptions' `dependency`, `failureKind`, `target` and `errorCode` in Application Insights. A 403 soon after the settings is the web app's storage role not working yet. A DNS or 403 failure with the link present means check the zone's A record and that the link is `Completed`.
- **Start refuses because the alert is Fired.** An earlier failure fired the checkout-failure alert, and it is still Fired, so the real fault would open no thread. Wait until it resolves (about 16 minutes after the last failed checkout), or run Start with `-WaitForAlertResolve`. Don't delete the link by hand to get around it.
- **Prepare says the warm-up failed.** A checkout was unhealthy after the last restart. Read the exceptions as for the first item, run Prepare again and check `Status` before you Start; the failure may have fired the alert.
- **Prepare says the alert is Fired.** A checkout failed during Prepare and fired it. Do not Start. Wait the time Prepare printed, run `Status` until it says the alert is not Fired, then run Prepare again (it restarts nothing). Prepare already deleted the stale thread it opened; if it says it could not, delete that thread in the SRE portal and never approve a card in it.
- **Prepare waits before it changes anything.** The order identity's storage role is younger than `-RoleSettleMinutes`. It waits for the role to settle. Pass `-RoleSettleMinutes 0` only if you know the role is in effect.
- **Prepare stops because the role is not there.** Run `Deploy-TicketingWorkload.ps1` with T13 in the skin; it creates the assignment.
- **`Status` shows a card from before this run.** It is in a thread from an earlier alert or an aborted start. Read its text. If you don't want it, Deny it in the portal.
- **The agent's table has no code or Bicep row.** The agent was not signed in to GitHub. Sign in, as in [step 3](#3-deploy-the-sre-agent), and run it again.
- **Start sees no failure.** The app may be using a cached answer for the storage name. Reset, then Start with `-RestartApp`. Record how long it took. A restart logs a `ReleaseStarted` event for the same release; the skill and the handler fragment tell the agent that a repeat of the same SHA and version is a restart, not a new release, and you should check it says so.
- **The card is not exactly the allowed action.** Deny it. Note what the agent proposed instead: it is a finding about the skill, not something to approve.
- **The card fails with an authorization error.** `LinkedAuthorizationFailed` naming `virtualNetworks/join/action` means the network-scope assignment is missing: the live run showed the link create needs it. Otherwise the grant is probably not working yet. Wait, then read the role assignments on the zone and the network.
- **A deployment fails with a link conflict.** A link to the network already exists under another name. Delete the extra link in the portal (Private DNS zones, the zone, Virtual network links), or run Reset first.
- **`Deploy-SreAgent.ps1` refuses the identity's grants.** The skin does not name T13 but the identity holds its grant, or the slot's `KnownGrants` hook is not found. Name T13 in the skin.
- **Telemetry shows nothing.** Ingestion lags a few minutes. `Status` says "not available" rather than failing.

## What is proven and what isn't

**Seen in the live run.**

- The link create needs the network scope. Without the virtual-network-scope Private DNS Zone Contributor assignment, it fails with `LinkedAuthorizationFailed` because `virtualNetworks/join/action` is missing on the network. With both scopes it works.
- With the link deleted, the app reports `failureKind` `http`, the storage host as the `target` and a 403, not a DNS name error: public access is disabled, so the account refuses the public address the name resolves to.
- The agent's card came about 3 minutes 24 seconds after the fault, and it was exactly one `az network private-dns link vnet create`.
- Recovery was immediate after the link was created, and no DNS cache delay was observed.
- The start race happened: a transient cold-start 500 fired the alert before the fault, and the real fault then failed 266 of 266 checkouts over 20 minutes with no new thread or card. The alert resolved about 16 minutes after the last failed request.
- Prepare itself fired the alert once: the first checkout after its restart returned 500 ("could not get a managed identity token"), because the order identity's storage role was not yet usable, and the alert opened a thread with no card. The warm-up passed afterwards. A second Prepare later the same day ran clean.
- A card waited in the agent's thread while the run record of an aborted Start said there was none.
- The agent was not signed in to GitHub, so it read neither the app repository nor the dependency's Bicep.

**Seen in the second live run, with the Prepare fixes.**

- Prepare took a while: a first run of a few minutes ending with the alert Fired (see [the Prepare race](#prepare-must-not-fire-the-alert)), then a no-op, then a warm-up of about four minutes. Start ran with the alert not Fired and a baseline of 34 checkouts and no failures.
- The timeline from removing the link: the first failed checkout about 3 seconds later, the alert about 21 seconds, the agent's thread about 1 minute 21 seconds and the Review card about 3 minutes 32 seconds. The card was exactly the one allowed action, an `az network private-dns link vnet create` in the ticketing group.
- After your Approve the Activity Log showed exactly one link write, made by the agent's identity, which took about a minute to succeed. Checkout was healthy again about 30 seconds after the write started, and the alert resolved about 21 minutes after it. `Status` gave the right verdict (the card was exactly the allowed action and the run recovered) and `Reset -DeleteThreads` left it clean.
- The agent used its monitoring and cross-layer skills, ruled out layers one by one and saved a record before it proposed anything. It said plainly that it had not read the code or the Bicep (GitHub was not connected) and kept the root cause at high but not confirmed.
- It got one detail wrong: it claimed a separate write before its own card, but the Activity Log shows only the one write, so its recovery confidence came from a misread. It also quoted some times a minute or two earlier than the Activity Log. Check its claims against the log.
- The release closing check hook blocked twice on the thread and then completed.
- `Status -Wait` died with an HTTP 401 after about 25 minutes, because the agent's data-plane token expired in a long wait. Re-run it. The time `Status` records for the card and the link restored is when the script first saw them, not when they happened.

**Checked offline.** The Bicep compiles with the slot off and on (Bicep 0.49), and the compiled template has exactly the 16 resources and 3 role assignments listed above. The tests pin the grant: the role, the two scopes, and that no other role exists. The names the Bicep derives match the ones the scripts derive. The link toggle, the read-back after a failed write, the app-settings merge, the card check, the readiness rows, the `Prepare` role wait, health probes before any checkout, warm-up, alert check, stale-thread delete and repeat run, the `Start` refusals (including a Fired alert and the wait switch), `Status` (including a stale record and no record), `Reset` and the order of a removal all run against a mocked `az`.

**Checked against Microsoft Learn (source text, not a portal).** Regional VNet integration needs a Basic or higher plan, an empty subnet of at least `/28` (`/26` recommended) delegated to `Microsoft.Web/serverFarms`, in the app's region. An integrated app uses the network's DNS, and with no custom DNS that includes private zones linked to the network. The blob private endpoint uses the zone `privatelink.blob.core.windows.net`. Creating a private endpoint does not by itself block the public endpoint, so the account disables it. A zone can have one link per network. `az network private-dns link vnet create` and Private DNS zones, then Virtual network links, then Add in the portal create a link. Private DNS Zone Contributor holds `privateDnsZones/*` and `virtualNetworks/join/action`. Role assignments can take up to 10 minutes.

**Re-run live since the fixes.** The start-race refusal, the Prepare guards (health probes, alert check, stale-thread delete, repeat run), the alert check in `Start` and the live-first `Status` ran in the second live run and behaved as described above. Still not known: whether the warm-up can be made to stop the first checkout failing, because no read-only call proves the identity can get a storage token. The follow-up pull request, the `what-if` of the Bicep fix and the removal are not recorded as checked here. A fresh subscription has not been tried.

**Not measured.** The build time, the grant delay for these two scopes and any time beyond the card and the recovery above. The catalog's run times say "Not measured" and must stay that way until the owner records the run in [status and evidence](status-and-evidence.md).

## What is left to check

Done in the second live run: the thread and card after the fault, `Status` reporting the card, the card being exactly one link create, the recovery time, the 403 from the storage host and `Reset`. Still open:

1. The agent is connected to GitHub first, and its layer table cites the app's code and the dependency's Bicep as well as the network and DNS layers.
2. Prepare ends without a failed checkout and says the next Start is clean. In the latest run the first Prepare did not (one early failed checkout fired the alert), which the second Prepare reported correctly. A way to stop the first warm-up checkout failing is not built.
3. The follow-up GitHub issue and pull request, and the `what-if` of the Bicep fix.
4. That `Remove-TicketingWorkload.ps1` leaves nothing, and that `Remove-SreAgent.ps1` accepts the identity afterwards.
5. A `Status -Wait` that refreshes the agent's data-plane token, so it does not stop with a 401 after about 25 minutes.
