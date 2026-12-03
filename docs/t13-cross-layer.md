# T13: Cross-layer (everything is Succeeded and checkout still fails)

Show a fault whose symptom and cause are in different layers. The ticketing web app stores each order in a storage account that only a private endpoint can reach. A private DNS link is missing, so the app's network resolves the storage name to the account's public address, which the account refuses. Every resource is green, every deployment said Succeeded, and checkout fails. The agent walks the layers one at a time, reads the app's code and the dependency's Bicep beside the live state, and proposes one Review card: create the missing link. You click **Approve**.

**Nothing on this page has run against a live subscription.** The scenario is registered in the catalog as `to-build` on purpose, and everything below is unproven until the live window. [What is proven and what isn't](#what-is-proven-and-what-isnt) says so item by item, and nothing in the scenario has been measured: no build time, no time to the card, no recovery time.

T13 is opt-in and needs [T12](t12-friday-release.md): it adds a network layer to the ticketing workload and reuses its web app, alert, response plan and GitHub guard. Present from the generated `.local/presenter-runsheet.md`; this page is the runbook for the setup and the incident. Ask your AI tool to run it, or follow it yourself. Either way you do the human steps in [the list below](#what-only-you-do).

## What you will show

- A green deployment is not a healthy system. The portal shows every resource healthy while checkout fails.
- The agent reads code and infrastructure together: the app's code for how it builds the storage host and reports a failure, the dependency's Bicep for what the team declared, and the live zone, links, records and telemetry for what is true.
- It reasons across layers and shows its elimination: release, symptom, app settings, identity, storage account, VNet integration, private endpoint, DNS records, then the zone's links.
- It proposes one reversible change behind a click, and the permanent fix goes to Copilot as a pull request that adds one resource to the Bicep.

## What it does

1. Deploy the dependency with the ticketing workload, healthy: the network, the private endpoint, the storage account and the zone, with the link in place.
2. Deploy the SRE agent. Applying its configuration adds the `cross-layer-rca` skill, a short handler instruction and ask and deny rules.
3. Prepare: point the web app at a release that has the order store, attach the order identity, set the settings and prove checkout succeeds.
4. Start: send checkout traffic, wait a baseline, then delete the link.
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

What the app reports depends on the storage rules and on what the name resolves to: a failed lookup is `ENOTFOUND`, an unreachable address a connect error, and a public address the account refuses is HTTP 403, each with the host. This design disables public network access on the account, so a missing link should show as 403 with the storage host. That is a prediction, not an observation: the live window records which one you actually see. The agent cannot resolve the name from inside the app, and its skill says so: what it can show is the zone, its links and records, the telemetry and the code.

## What you can and can't claim

Say these plainly; the skill and the handler instruction are written to match.

- **Review gates the Azure write.** The link waits for your click because the response plan is in Review mode. Nothing in chat approves it, and the agent never switches mode. GitHub stays on `ask`.
- **A completed card means a person approved it.** The command runs under the agent's own identity, not yours, using the one new grant.
- **It is one cause by design.** The scenario plants one fault. It does not show that the agent finds every multi-layer fault. A second cause, such as a missing data-plane role, would need a role-assignment write that this scenario denies and leaves to the pull request.
- **Recovery time is unknown.** A cached name may delay recovery after the link exists. The agent is told never to name a delay or to say the alert will clear.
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
| Why two scopes | The link is a child of the zone. Joining a network is an action on the network, so the role is assigned there too. This is the least-privilege reading; the live window records whether the network scope was needed |
| Not chosen | Network Contributor (it can change the networks themselves). A custom role (the definition would outlive the group, and the removal would leave something behind) |

The retained subscription Monitoring Contributor grant already gives the agent `*/read`, so reading the zone, links, endpoint and records needs nothing new. The agent's tool policy denies the named commands that could change the network, the storage account, the identities and the role assignments, and asks for the one allowed command. A generic write such as `az rest` is not denied, because other scenarios need it: Review mode and your reading of the card are what hold it to one command, which is why `Status` checks the card text.

`Deploy-SreAgent.ps1` refuses a retained identity that holds a grant it does not know, and park and readiness report one as drift. The slot's `KnownGrants` hook lists these two assignments so all three treat them as owned; `tests/Test-TicketingTemplate.ps1` pins the role and both scopes, so any other role fails the build.

**Grant delay.** Learn says a role assignment can take up to 10 minutes to take effect. Earlier grants in this repo took 5 to 27 minutes to work. `Deploy-TicketingWorkload.ps1` prints the grant time: deploy the parent after it, and expect the `T13-agent-grant` readiness row to be pending until then. The row reads that the assignment exists, not that it works.

## Prerequisites

Everything [T12](t12-friday-release.md#prerequisites) needs, plus:

- The T12 workload deployed and its alert working, with App Service quota in the region your skin names.
- A release of the app that has the order store. It is in the app repository's `main` branch but not in `v1.1.0` to `v1.3.0`. It ships in `v1.4.0`, which the app repository has prepared but not yet tagged, so create that tag first. From `v1.4.0` the default checkout is healthy without a payment gateway, so the link is the only fault. `Prepare` stops and says so if the release cannot be downloaded.
- The dependency's Bicep in the app repository, so the agent can read it. [The files to copy](t13-app-repo-additions/README.md) are in this repository.
- A decision from the owner on [the new grant](#new-grant-owner-decision).

## 1. Switch it on

Add `T13` to `sre.requiredScenarios` in your private skin next to `T12`. `Select-SreScenarios.ps1 -Select T12,T13 -SkinPath <your skin>` does it with a preview. T13 needs no skin section of its own and takes the app version as a runner parameter (`-AppVersion`, default `v1.4.0`).

The catalog says `to-build`, so `Deploy-TicketingWorkload.ps1`, `Deploy-SreAgent.ps1`, `Initialize-SreConfiguration.ps1` and `Test-SreReadiness.ps1` refuse a skin that names T13. Their `-WhatIf` previews only warn. To run it live from your branch, set `status.state` to `existing` in `config/scenarios/src/cross-layer.json` and regenerate (see [Adding a scenario](contributing.md#flip-the-catalog-to-existing)), and do not merge that change before the scenario has run live once.

## 2. Deploy the dependency

```powershell
.\scripts\Deploy-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Read the what-if. With T13 it adds the resources in [the map](#resource-map) and the three role assignments, and changes nothing else; if it shows anything you did not expect, stop. Then run it without `-WhatIf`. It deploys the dependency healthy, with the link, and it prints the grant time: wait [the grant delay](#new-grant-owner-decision) before deploying the parent.

## 3. Deploy the SRE agent

Follow [T12 step 3](t12-friday-release.md#3-deploy-the-sre-agent). The apply adds the `cross-layer-rca` skill, the handler instruction and the ask and deny rules from `config/acts/cross-layer`. The agent stays in Review mode, and the GitHub `ask` policy stays on.

## 4. Prepare

```powershell
.\scripts\Invoke-CrossLayer.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Prepare -WhatIf
```

Prepare checks the dependency exists, restores the link if a past run left it absent, attaches the order identity, sets `ORDER_STORE_ACCOUNT_URL`, `ORDER_STORE_CONTAINER` and `ORDER_STORE_CLIENT_ID`, points the app at `-AppVersion`, then proves five checkouts succeed. It sets no payment setting: a default v1.4.0 checkout is healthy, because an unset `PAYMENT_GATEWAY_URL` simulates the authorisation and `PAYMENT_GATEWAY_REQUIRED` stays unset. With the link missing, the only part of checkout that fails is the order-store write; the payment step still passes. It sets only the settings that differ, never prints a setting, and warns if a SAS token is set. A 403 or a 500 right after the settings is usually the app's storage role not working yet; Prepare waits up to `-HealthyTimeoutMinutes` and does not let you Start until checkout passes.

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

Start checks the app serves the order-store release, the identity and the link are in place, exactly one alert rule is enabled and the agent is ready. It starts checkout traffic, waits `-BaselineMinutes` of all-200 checkouts, deletes the link, and waits up to 10 minutes for the first failed checkout. If none comes, the app may be answering from a cached name: wait, or Reset and Start again with `-RestartApp`. That delay has not been measured.

`Status` records when each step first happened (link removed, first failure, alert, thread, agent message, card pending, card completed, link present again, healthy again) and, when a card is waiting, prints its text in full with a verdict. The verdict is exact only when the command is `az network private-dns link vnet create` with this scenario's group, zone, link name and network and registration off, and no other option, chained command, pipe or redirect. Anything else is flagged, and you deny it. `Status` never approves.

### The card

[Where to find the Approve card](t09-native-containerapp-closed-loop.md#7-approve-the-governed-fix). Read the command on it, not just the agent's prose. If you would rather not wait, run `Invoke-CrossLayer.ps1 -Action Reset`, which puts the link back; tell the room the old card is stale, and **Deny** it, never approve it later.

### Reset

```powershell
.\scripts\Invoke-CrossLayer.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Reset -DeleteThreads
```

Reset stops this run's traffic, creates the link unless a link to the network already exists (the approved card made it), and removes this run's threads and any stale card with them. It leaves the app on the order-store release so the next Start is quick. `-RestoreFridayRelease` also deletes the four order-store settings and sets the app back to the Friday release's last good version, so `Invoke-FridayRelease.ps1` can run. The two scenarios share the web app, so run one at a time.

## How the permanent fix works

The link the card created is not in any code. After recovery the agent offers one follow-up: a GitHub issue assigned to Copilot in your repository, asking for the missing link in `infra/orders-store/main.bicep`, named the same as the link the card created. Creating it stops for a second **Approve**, exactly as in [T12](t12-friday-release.md#how-the-fix-works). Copilot's pull request adds one resource. Expect `az deployment group what-if` of that Bicep to show one added resource while the link is still missing (run it before you approve the card, if you want to show it), and no change once the card has created the link under the same name. Neither result has been observed.

## What only you do

- Decide on [the new grant](#new-grant-owner-decision).
- Copy the dependency's Bicep into the app repository and tag a release that has the order store ([the files](t13-app-repo-additions/README.md)).
- Sign in to GitHub once per build, as in T12.
- Click **Approve** on the link card. Check its text first.
- Click **Approve** on the GitHub issue card if you take the follow-up.

## Time and cost

Not measured. The build, the time to the card and the recovery time are all unknown until the live window, and the catalog says so. The storage account, the private endpoint and the private DNS zone are billed items, small next to the paid agent. VNet integration needs a Basic or higher plan, and the ticketing plan already is. Check current Azure pricing and the [cost reference](sre-cost-and-demo-fidelity.md) before you quote a number. The agent bills while the parent exists: park it between sessions.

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
- **Start sees no failure.** The app may be using a cached answer for the storage name. Reset, then Start with `-RestartApp`. Record how long it took. A restart logs a `ReleaseStarted` event for the same release; the skill and the handler fragment tell the agent that a repeat of the same SHA and version is a restart, not a new release, and you should check it says so.
- **The card is not exactly the allowed action.** Deny it. Note what the agent proposed instead: it is a finding about the skill, not something to approve.
- **The card fails with an authorization error.** The grant is probably not working yet, or the network scope was not enough or not needed. Wait, then read the role assignments on the zone and the network; this is one of the things the live window settles.
- **A deployment fails with a link conflict.** A link to the network already exists under another name. Delete the extra link in the portal (Private DNS zones, the zone, Virtual network links), or run Reset first.
- **`Deploy-SreAgent.ps1` refuses the identity's grants.** The skin does not name T13 but the identity holds its grant, or the slot's `KnownGrants` hook is not found. Name T13 in the skin.
- **Telemetry shows nothing.** Ingestion lags a few minutes, and the queries in `Status` have not run against a live workspace. `Status` says "not available" rather than failing.

## What is proven and what isn't

Everything is unproven until the live window. What exists today is code, and offline tests with a mocked Azure.

**Checked offline.** The Bicep compiles with the slot off and on (Bicep 0.49), and the compiled template has exactly the 16 resources and 3 role assignments listed above. The tests pin the grant: the role, the two scopes, and that no other role exists. The names the Bicep derives match the ones the scripts derive. The link toggle, the read-back after a failed write, the app-settings merge, the card check, the readiness rows, the `Prepare`, `Start` refusals, `Status`, `Reset` and the order of a removal all run against a mocked `az`.

**Checked against Microsoft Learn (source text, not a portal).** Regional VNet integration needs a Basic or higher plan, an empty subnet of at least `/28` (`/26` recommended) delegated to `Microsoft.Web/serverFarms`, in the app's region. An integrated app uses the network's DNS, and with no custom DNS that includes private zones linked to the network. The blob private endpoint uses the zone `privatelink.blob.core.windows.net`. Creating a private endpoint does not by itself block the public endpoint, so the account disables it. A zone can have one link per network. `az network private-dns link vnet create` and Private DNS zones, then Virtual network links, then Add in the portal create a link. Private DNS Zone Contributor holds `privateDnsZones/*` and `virtualNetworks/join/action`. Role assignments can take up to 10 minutes.

**Not shown anywhere I could read.** That creating a link needs `virtualNetworks/join/action` on the network (the built-in role includes it, so the grant has two scopes); that the agent can create a link under this grant at all; what the app reports when the link is missing (the 403 prediction); that the agent's own identity can run the command from the card.

**Not run.** No deployment, no Prepare, no Start, no card, no recovery, no pull request, no `what-if`. The Log Analytics queries in `Status` are unrun. A fresh subscription has not been tried.

**Measured nothing.** There is no build time, no time to the first failure, no time to the card, no recovery time, no DNS cache delay and no grant delay for these two scopes. The catalog's run times say "Not measured" and must stay that way until a live window records them in [status and evidence](status-and-evidence.md).

## What the live window must check

1. The two role assignments exist, and how long after the deployment the agent could use them.
2. With the link deleted, what the app reports: the `failureKind`, the `target` and the `errorCode` of the exceptions, and the time from the deletion to the first failed checkout.
3. That the agent ruled the layers out in order, named the missing link, and said it cannot resolve the name from the app.
4. That the card is exactly one `az network private-dns link vnet create`, and the agent's identity can run it without the network-scope assignment, or needs it.
5. How long checkout takes to recover after the link exists, and whether a cached name delays it.
6. That `Reset` and `Remove-TicketingWorkload.ps1` leave nothing, and that `Remove-SreAgent.ps1` accepts the identity afterwards.
