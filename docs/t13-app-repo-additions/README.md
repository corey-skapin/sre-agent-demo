# What to copy into the app repository for the cross-layer scenario (T13)

The agent reads code and infrastructure together: the app in your app repository (the `release.appRepository` in your skin; `app/orders.js` is already there) and the Bicep of the dependency the app writes to. That Bicep is not in the app repository yet, and this repository cannot push there, so the file is kept here for you to copy.

## What to copy

| From this repository | To the app repository |
| --- | --- |
| `docs/t13-app-repo-additions/infra/orders-store/main.bicep` | `infra/orders-store/main.bicep` |

Commit it to the branch the agent's code connection points at (usually `main`). Nothing else changes: the app, its tests and its release workflow stay as they are.

## What it is, and what it leaves out on purpose

The file describes the private order store as the team deployed it: the virtual network, the web app's VNet integration, the storage account that only a private endpoint can reach, the identity the app signs in with, the private DNS zone and the private endpoint's zone group. It does **not** declare a virtual network link between the zone and the network. That is the planted fault: the code the agent reads has the same gap as the live environment, so the permanent fix is one added resource, and `az deployment group what-if` shows it as exactly one create.

It is a copy of `infra/ticketing/modules/cross-layer.bicep` with three differences. It takes its names as parameters. It has no link resource. It has no role assignment for the SRE agent, because that grant is not the app team's code. The names it derives are the ones the skill and the runner expect (`vnet-<prefix>-ticketing`, `pe-<prefix>-ticketing-orders-blob`), so keep its defaults.

## One more thing the live window needs from the app repository

The order store is only in releases after `v1.3.0`. `v1.1.0` to `v1.3.0` were tagged before `app/orders.js` existed. Tag a release that contains it (`v1.4.0`, whose version the app repository has prepared but not yet tagged) so `Invoke-CrossLayer.ps1 -Action Prepare` can point the web app at it. Until then Prepare stops and says so.

## Check it before you commit

```powershell
az bicep build --file infra/orders-store/main.bicep
```

It compiles with no warnings against Bicep 0.49. Nothing here has been deployed.
