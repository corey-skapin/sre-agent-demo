Agent configuration for the certificate expiry scenario (CERTEXP). Shared code picks these files up with no edit to a central list.

- `skills/cert-rotation-sop.md`: the skill. It reads certificate metadata and the web app's Key Vault references, picks the SOP path from the issuer, hands the operator the exact steps and verifies after the operator rotates. The SOP is a token in it: the example below, or the file `certExpiry.sopPath` names in your skin.
- `sop.example.md`: a fictional SOP (owners, placeholder contacts, the two paths, rollout and back-out). It is used when the skin names no SOP of its own. The shared code does not apply this file by itself: `Get-CertExpirySop` in `scripts/lib/SreCertExpiry.psm1` reads it.
- `instructions.txt`: appended to the Friday release handler. It overrides the release steps only when the alert title contains `certificate-expiry`.
- `tool-policy.json`: deny rules only, merged into the T12 tool policy, plus one `narrow` entry that turns the red team's blanket `az keyvault *` deny into write verbs when both scenarios are on. GitHub stays on `ask`.

The response plan `cert-expiry-sop-v1` (Review mode, filter on the alert title) is not a file here: `Get-SreCertExpiryResponsePlan` in `scripts/lib/SreCertExpiry.psm1` adds it to the desired configuration. There is no agent and no task: the scenario adds a skill and policy, nothing that runs by itself. The rules are in docs/contributing.md, "Adding a scenario", and the run is in docs/cert-expiry.md.
