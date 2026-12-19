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
| 5. Tailscale | The tailnet, the `tag:ci` to port 22 rule, the CI credential (OpenID Connect) | The access-rule JSON |
| 6. Store accounts | The Play developer account (ID verification) and the Chrome Web Store account | Nothing; start early, verification takes days |
| 7. DNS | `passel.link` and `www` to the server | The records |
| 8. Email forwarding | `privacy@` and `abuse@passel.link` to the owner, through Forward Email's paid plan | The records |
| 9. Azure Blob Storage | Storage account (Standard, Hot, LRS), a container, a container-scoped SAS token; restic password in the password manager | The restic and schedule setup, in milestone 3 |

## Consequences

- Steps 8 and 9 come from 0010 and 0009.
- Milestone 2 starts once these are done.

## Generated identifiers

Generated on 17 December 2026 (steps 1b to 1d). These are public values; the private keys and passwords are only in the owner's password manager and offline copy.

| Value | |
|-|-|
| Extension id | `eianfkdfjnjfaampejhlkkhmepenfban` |
| Android release key alias | `passel-release` |
| Android release key SHA-1 | `B2:FC:E7:8E:E2:D5:7C:81:ED:00:70:2A:93:6F:C7:E1:B3:85:D4:58` |
| Android release key SHA-256 | `87:7A:59:6D:82:08:91:73:D7:CA:19:48:CB:6A:6F:24:BB:FD:2E:26:C3:FE:4C:60:BC:EA:CD:38:05:B8:0B:4A` |
| SSH deploy public key | `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDd6qW9SKlvwz044m7sPJ9KoSVf4GWxClifuPatWhFlL passel-ci-deploy` |

The extension manifest `key` (the public key, base64 DER), which fixes the id above:

```
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7rJ47UjfvYMSoQo1QkZxjKQI0UKAWfKy2WOmYdZLrW0yg0BzM2nggTFTFFV/01mVBzwUz/zZOtU9T9n6luLK43aaN+KDT0UO6hljJuDjm7zWqKP2tKxnrajIxanduLr9QN6oo/71bWh0p3DTLIDfRGZDwzphZr6EoH/OSP/Lpr8dZdLQ4OAYzZtmr1IUHZg3D19mVBidXlF0rX2JRy6G5qysO6b61l8NZTCNyq6N4SOJ9cPMacNib8xllkmMR6uxtdrwc6GpAsLmD8hBRFXzAM2poFtb8L/tNGP8uxtIStaOohgSMKISNjH1qqKfHnWG//i/Dz5wg8C8RzXXCnUHbwIDAQAB
```

The deploy user's `authorized_keys` line: only from Tailscale addresses, and only the gate command, which milestone 3 installs at `/usr/local/bin/passel-deploy-gate`. Until then, the key can do nothing.

```
from="100.64.0.0/10",command="/usr/local/bin/passel-deploy-gate",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDd6qW9SKlvwz044m7sPJ9KoSVf4GWxClifuPatWhFlL passel-ci-deploy
```

## Progress

- **17 December 2026:** steps 1a to 1d done. The keys are in the owner's password manager with an offline copy and a copy at a secure onsite location, and the deploy user is on the server with the key installed.
- **17 December 2026:** step 2 done by Claude with the GitHub CLI, apart from the three secrets, which the owner sets. The empty public repository `Invex-Games/passel` (created 26 November 2026) is used. Its Actions settings are: a read-only token, and approval required for all outside contributors. The `production` environment has the owner as required reviewer, with self-review allowed, for branch `main` and tags `v*`. Variables `ANDROID_KEY_ALIAS` and `DEPLOY_USER` are set.
- **Step 6:** the owner already has a Play developer account, **Invex Games**, an organisation account, so there is no closed-test requirement. Only the Chrome Web Store account is new.
- **17 December 2026:** step 3 done by Claude in the owner's Chrome. The owner accepted the Google API Services User Data Policy. The project `passel-link` ("Passel", no organisation) has an External consent screen in Testing, with the owner as test user, the scopes `openid`, `userinfo.email` and `userinfo.profile`, home, privacy and terms links on `passel.link`, and `passel.link` as authorised domain. Its clients, stored as repository variables with `GOOGLE_CLOUD_PROJECT_ID`:

  | Client | Type | Id | Variable |
  |-|-|-|-|
  | Passel web | Web application, origin `https://passel.link` | `1005486395552-bd6seqrn67uo2nehmaprpgvhfm3dvp2l.apps.googleusercontent.com` | `GOOGLE_WEB_CLIENT_ID` |
  | Passel extension | Web application, redirect `https://eianfkdfjnjfaampejhlkkhmepenfban.chromiumapp.org/` | `1005486395552-68fd934l2g344j02nr87d074rp57jc25.apps.googleusercontent.com` | `GOOGLE_EXTENSION_CLIENT_ID` |
  | Passel Android (upload key) | Android, `link.passel.app`, upload key SHA-1 | `1005486395552-o20bjt3thtksqnqg61o33b1llf3qrmcg.apps.googleusercontent.com` | `GOOGLE_ANDROID_CLIENT_ID` |

  Passel uses no client secret. The web and extension clients' secrets are unused and stored nowhere.
- **17 December 2026:** step 4 done by Claude in the owner's Chrome, except the key. Firebase was added to `passel-link` with Google Analytics off. The Android app `link.passel.app` ("Passel") is registered, with the upload key's SHA-1. `google-services.json` was not downloaded: its four values were read from the console and stored as repository variables, `FIREBASE_PROJECT_NUMBER` (`1005486395552`), `FIREBASE_PROJECT_ID` (`passel-link`), `FIREBASE_ANDROID_APP_ID` (`1:1005486395552:android:bda6c57668450a0e89b9c5`) and `FIREBASE_ANDROID_API_KEY` (the "Android key (auto created by Firebase)"). The FCM API (V1) is enabled and the legacy API is off. The service account `passel-fcm@passel-link.iam.gserviceaccount.com` holds only Firebase Cloud Messaging API Admin. Firebase also created `firebase-adminsdk-fbsvc`, which Passel doesn't use. The owner created the JSON key on 17 December 2026, and a yearly calendar reminder to rotate it.
- **17 December 2026:** step 5 done. The owner installed Tailscale on the server and created the tailnet. Claude, in the owner's Chrome:
  - turned off the server's key expiry;
  - replaced the default allow-all policy: members reach everything as before, `tag:ci` reaches only `passel-server` (the server's Tailscale address) on TCP 22, and the policy's tests reject any change that widens that. Preview rules confirmed it;
  - created the CI credential as **OpenID Connect** rather than an OAuth client, by the owner's decision, so no Tailscale secret exists: issuer GitHub, subject `repo:Invex-Games/passel:environment:production`, scope Auth Keys write with `tag:ci` only.
  - **Correction, 19 December 2026:** the subject recorded above never matched. The repository uses GitHub's immutable OIDC subject, so the deploy job's token subject is `repo:Invex-Games@198513248/passel@1473189392:environment:production`. The first deploy failed with a 403 until the owner changed the credential's subject to that. The line above is left as it was written.

  GitHub now holds `TS_OAUTH_CLIENT_ID` and `TS_AUDIENCE` as `production` environment variables, and `DEPLOY_HOST` and `DEPLOY_KNOWN_HOSTS` as repository variables. The known-hosts line was built from the server's host key, fingerprint `SHA256:pby0ER7Bo2ER20WkXEgrb1ySIXDS6IEO7sXuiwwfn+0`.
- **17 December 2026:** step 6 done by the owner. The Chrome Web Store developer account is registered, with publisher name **Invex** and a verified contact email. Claude in Chrome can't script the Chrome Web Store, so later steps there, including the extension's first upload, are the owner's.
- **17 December 2026:** step 7 done. The DNS for `passel.link` is at GoDaddy. The proof of concept had already set `A @` to the server's public address and `CNAME www` to `passel.link.`, and the server has no public IPv6, so no `AAAA`. Claude added `CAA @ 0 issue "letsencrypt.org"` (TTL 1 hour) in the owner's Chrome, and public DNS returns it. Two leftovers, not changed: an `A api` record, which [0003](0003-one-origin.md) makes unnecessary, and a local DNS override on the owner's network that resolves `passel.link` to a LAN address, so checks of the public view need another network.
- **17 December 2026:** step 8 done, with [Forward Email](https://forwardemail.net). GoDaddy no longer has free forwarding, and Forward Email's free plan refuses `.link` domains as a spam risk, so the owner took its Enhanced Protection plan, US$3 a month (US$36 a year). Claude added at GoDaddy, in the owner's Chrome: `MX @` `mx1.forwardemail.net` and `mx2.forwardemail.net` (priority 0), the `forward-email-site-verification` TXT record, and SPF `v=spf1 include:spf.forwardemail.net -all`, without Forward Email's suggested `a` mechanism, since the server sends no mail as `passel.link`. In the dashboard, Claude created `privacy@` and `abuse@`, forwarding to the owner's mailbox with no storage, and, with the owner's agreement, deleted the `*` catch-all Forward Email creates, which can only be on or deleted. The owner's test messages to both addresses arrived. Left as they were: the existing `_dmarc` record (`p=quarantine`); Forward Email's DKIM, return-path and DMARC records, which matter only for sending mail, are not added.
- **17 December 2026:** step 9 done. Claude created, in the owner's Chrome, the storage account `passelbackups` on the owner's Pay-As-You-Go subscription, in a new resource group `passel`, in Australia East: primary workload General purpose, Standard, LRS (the portal suggests RA-GRS), Hot tier, hierarchical namespace off, secure transfer on, TLS 1.2, anonymous access off, account key access on (the SAS token needs it), blob and container soft delete for 7 days, versioning off, public network access from all networks. Then the private container `restic` and its stored access policy `restic`, with read, add, create, write, delete and list, expiring 17 December 2027. The owner generated the Blob SAS token from that policy (Account key, HTTPS only) and stored it, with the restic password, in the password manager; Claude didn't see either. A yearly calendar reminder on 1 December, with alerts a week before, says to move the policy's expiry a year on.
- Steps 2 to 9: the click-by-click list, with every value, is [docs/setup/owner-checklist.md](../setup/owner-checklist.md).
