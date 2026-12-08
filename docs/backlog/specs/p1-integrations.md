# P1-INTEGRATIONS: integrations and encrypted credentials

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-S.5, NFR-1, AC-1.3).

## Context

[ADR 0003](../../decisions/0003-web-and-worker-split.md). NFR-1 sets the least-privilege scopes for each provider.

## Scope

- Integrations: vSphere, GitHub (fine-grained token or app, this repository only), Cloudflare (zone-limited token), GCS state bucket, fleet-cmdb; backup targets arrive in Phase 5.
- Encryption key present only in the worker's environment.
- Show last successful check and credential age.

## Notes from the build

- **Sealed credentials.** `CredentialBox` uses X25519 with an ephemeral key, HKDF-SHA256 and AES-256-GCM. Both roles get `CREDENTIALS_PUBLIC_KEY`, and only the worker gets `CREDENTIALS_PRIVATE_KEY` (`bin/rails credentials:keypair` makes a pair). The web app can seal a credential but never open one. Each box is bound to its integration and to where the credential is sent: the ESXi server and its pinned certificate, or fleet-cmdb's address. A box copied to another integration won't open, and neither will a box whose address was changed, through the form or straight in the database. A change of address needs the credential typed again. The worker refuses a public key that is the example key, or one its private key doesn't match. In production, a web container started with the private key refuses to boot. Changing the key pair makes every saved credential unreadable, and each must then be saved again.
- **Settings.** Settings → Integrations lists the five providers with status, last successful check and credential age (*rotate* after 180 days; a warning 14 days before a learnt expiry). Each provider's connection details have a closed shape (`Integrations::Catalog`). The credential field is write-only, and blank keeps the saved one. Saving needs an authenticator code (`change_integration`) and is audited as `integration.changed`, with the secret by name only.
- **Connection tests.** A test runs on the worker as the catalog job `integration_check` (ADR 0003 amended), started by each save and by the Test button. The checks run over HTTPS with no compression, a 10-second timeout per read, a 30-second deadline per request and a 1 MB cap, all enforced while the answer streams, and no redirects. A self-signed ESXi host is trusted only by its pinned SHA-256 certificate fingerprint, and nothing is sent to a host that doesn't match. An untrusted host's test reports the fingerprint to pin. Only the latest test of an integration records its result, and one that breaks on anything unexpected records a failure. A new test can't start while one is running. A failed check ends the run as `check_failed`. Results go to the run log and onto the integration, both masked, and the Settings page updates live.
  - ESXi host (vSphere SOAP API): signs in, refuses root, and reads the account's privileges on the host's root folder. It must hold what Terraform needs to manage VMs and nothing under `Host.Config.*` (tenant port groups use a separate ESXi account and integration holding `Host.Config.Network`, ADR 0021), `Authorization.*` or the global settings and licences. A standalone host has no folders or pools to fence.
  - GitHub: accepts fine-grained tokens only. Checks that the token reads the repository and its pull requests and can write to no other repository, and records the token's expiry.
  - Cloudflare: checks that the token is active, reads DNS in each configured zone and sees no other zone, and records its expiry.
  - State bucket: signs a token request with the service account key, which is never sent. The account must list the prefix and be refused a listing outside it. The key's `token_uri` must be Google's.
  - Live secrets a test obtains, such as Google's access token or the ESXi session cookie, are masked as soon as they are known.
  - fleet-cmdb: reads hosts through fleet-cmdb's operator API (fleet-cmdb ADR 0033, proposed and not built yet). Until that API exists, this test reports that there is no operator API at the address.
- **Known limit.** A test proves the read side of least privilege. It cannot prove that a credential is unable to write without making a write, so write access is shown only where a provider reports it (GitHub's push permission).

## Acceptance criteria

- [ ] The web container's configuration contains no provider credential or decryption key (AC-1.3, spec).
- [ ] Each integration's test reports success or the exact failure, and a credential is never sent back to the browser.
