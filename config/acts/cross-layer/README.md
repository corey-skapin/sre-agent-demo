Agent configuration for the cross-layer scenario (T13). Shared code picks these files up with no edit to a central list.

- `skills/cross-layer-rca.md`: the skill. It walks the layers (release, symptom, app settings, identity, storage account, VNet integration, private endpoint, DNS records, then the zone's virtual network links), reads the app's code and the dependency's Bicep beside the live state, and proposes one Review card.
- `instructions.txt`: appended to the Friday release handler. It overrides the redeploy step only when no release explains the failure and the exceptions name the order store.
- `tool-policy.json`: ask and deny rules only, merged into the T12 tool policy. The one allowed command is asked for explicitly; every other network, storage, identity and role write is denied. GitHub stays on `ask`.

There is no agent, task or script here: the scenario adds a skill and policy, nothing that runs by itself. The rules are in docs/contributing.md, "Adding a scenario", and the run is in docs/t13-cross-layer.md.
