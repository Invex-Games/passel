# 0014: The owner-only steps, in order

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Owner-only steps in the [decision agenda](agenda.md)

## Context

Some steps need the owner's accounts, money or identity. They are done in one go after the decision session and before milestone 2, each needing what comes before it.

## Decision

| Step | Owner does | Claude prepares |
|-|-|-|
| 1a. Application id | Done: `link.passel.app` (0001) | |
| 1b. Extension manifest `key` | Stores the private key in the password manager, with an offline copy | Generates the key pair and computes the extension id |
| 1c. Android release keystore | Stores the keystore and passwords, with an offline copy | Generates it, prints its SHA-1 |
| 1d. SSH deploy key | Creates the deploy user and installs the key with its forced command, with sudo | Generates the key, the gate script and the `authorized_keys` line |
| 2. GitHub repository | Creates the public `passel` repository, the `production` environment with the owner as reviewer, and the secrets | Lists every variable and secret by name |
| 3. Google Cloud project | Creates it under "No organization", the consent screen (left in Testing) and the web, extension and Android OAuth clients | The origins, redirect URIs, extension id and SHA-1 |
| 4. Firebase | Adds Firebase, registers `link.passel.app`, creates the FCM-only service-account key | Where the key goes on the server |
| 5. Tailscale | The tailnet, the `tag:ci` to port 22 rule, the CI OAuth client | The access-rule JSON |
| 6. Store accounts | The Play developer account (ID verification) and the Chrome Web Store account | Nothing; start early, verification takes days |
| 7. DNS | `passel.link` and `www` to the server | The records |
| 8. Email forwarding | `privacy@` and `abuse@passel.link` to the owner | Nothing |
| 9. Azure Blob Storage | Storage account (Standard, Hot, LRS), a container, a container-scoped SAS token; restic password in the password manager | The restic and schedule setup, in milestone 3 |

## Consequences

- Steps 8 and 9 come from 0010 and 0009.
- Milestone 2 starts once these are done.
