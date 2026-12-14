# Example SOP: certificate expiry (fictional)

This is an example. Replace it with your own procedure: set certExpiry.sopPath in your private skin to your file, kept outside the repository. Every name, contact and system below is a placeholder.

## Owners and escalation

- Owner: the platform team (PKI owner). Contact: <PKI-OWNER-ROLE> at <PKI-OWNER-CONTACT>.
- CA contact for signing requests: <CA-CONTACT-ROLE> at <CA-CONTACT-DETAILS>. Expected turnaround: <TURNAROUND>.
- Escalation if 2 days remain and no new version exists: <ESCALATION-ROLE> at <ESCALATION-CONTACT>.
- Change record: raise a normal change in <CHANGE-SYSTEM> before the rollout. A certificate with 7 days or fewer left is an emergency change.

## Certificate inventory

Keep this table current. The agent takes the issuer type from it when it cannot read the certificate itself, and says that is where it came from.

| Certificate | Issuer type | Path | Dependents |
| --- | --- | --- | --- |
| demo-cert-expiry | A CA that Key Vault is not integrated with (an imported certificate) | B | The ticketing web app, through a versionless Key Vault reference |
| <CERTIFICATE-NAME> | <SELF-SIGNED, INTEGRATED CA OR OTHER CA> | <A OR B> | <DEPENDENTS> |

## Decision tree

1. Read the issuer of the certificate in Key Vault.
2. Issuer is Self (self-signed in Key Vault) or an integrated CA (DigiCert or GlobalSign): follow path A.
3. Any other issuer, including Unknown (an imported certificate) or a CA Key Vault is not integrated with: follow path B.
4. A certificate that does not match either path is not handled here. Escalate to the owner.

## Path A: self-signed or integrated CA (renews inside Key Vault)

1. Check that the certificate policy has an auto-renew lifetime action. If it has none, add one in the next planned change, and treat this as path B for the current expiry.
2. Check that a newer version of the certificate exists than the one that is about to expire. If it exists, go to rollout.
3. If no newer version exists, ask the owner to start a renewal in Key Vault and wait for the new version.
4. Rollout: confirm each dependent reads the certificate through a versionless Key Vault reference. Repoint any dependent that is pinned to a version.
5. Verify: the latest version has the new expiry, and each dependent serves it.
6. Back out: re-enable the previous version if the new one fails, and keep the old version until the next expiry.

## Path B: non-integrated CA (manual rotation)

1. Create a new version of the certificate in Key Vault with the issuer set to Unknown. This starts a pending request and keeps the current version in service.
2. Download the signing request (CSR) of the pending version.
3. Send the CSR to the CA contact above, with the change reference. Do not send anything else.
4. When the CA returns the signed certificate, merge it into the pending version in Key Vault. The merge makes it the latest version.
5. Rollout: confirm each dependent reads the certificate through a versionless Key Vault reference. Repoint any dependent that is pinned to a version. Restart a dependent only if its owner says it does not pick up a new version by itself.
6. Verify: the latest version has the new expiry, and each dependent serves it. Record the new expiry in the change.
7. Back out: if the new version fails, disable it so the previous version is the latest enabled one, repoint any pinned dependent to the previous version, and tell the owner. Keep the previous version until the next expiry.

Demo environment: the signing and merge steps (2 to 4) are done by one command that imports a new, longer-lived version of the same certificate. It stands in for the CA. In a real change you do steps 2 to 4 with the CA.

## What the agent does and does not do

- The agent tries to read certificate metadata (its read tool may refuse) and reads the dependents' settings, and gives the operator these steps with the real names filled in.
- The agent never reads certificate or secret contents, and never creates, imports, merges, deletes or changes anything in the vault. The operator does every step above.
- After the operator rotates, the agent reads the vault again and says what it verified and what is left.
