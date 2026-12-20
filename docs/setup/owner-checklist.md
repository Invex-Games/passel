# Owner checklist: steps 2 to 9

The owner-only steps from [decision 0014](../decisions/0014-owner-only-steps.md), with the exact values to enter. Do them in order: each step uses something from the one before. Steps 1a to 1d (the application id and the three keys) are done.

Tick each box as you go. Anything marked **Send to Claude** is a value milestone 2 or 3 needs; paste it into the session, or into the GitHub variable named next to it.

Names marked *provisional* are the ones milestone 3 will use in the generated workflows. If milestone 3 needs a different name, it says so and asks you to rename, rather than guessing. The deploy ([Deploying Passel](../deploying.md)) uses `DEPLOY_SSH_KEY`, `DEPLOY_USER`, `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS`, `TS_OAUTH_CLIENT_ID` and `TS_AUDIENCE` exactly as named here, so those are settled.

## Step 2: the GitHub repository

[Decision 0002](../decisions/0002-repository.md).

- [ ] **Create the repository** at github.com/new:
  - Owner: the organisation that holds Atom (`Invex-Games`).
  - Name: `passel`.
  - Description: `Send links, notes and files between your own devices.`
  - Visibility: **Public**.
  - **Don't** add a README, `.gitignore` or license: the local history is pushed as it is. It was pushed early, in milestone 2, and the MIT `LICENSE` was added afterwards in [#7](https://github.com/Invex-Games/passel/pull/7).
- [ ] **Actions, under Settings, then Actions, then General:**
  - Workflow permissions: **Read repository contents and packages permissions**.
  - Leave "Allow GitHub Actions to create and approve pull requests" off.
  - Fork pull request workflows: **Require approval for all external contributors**.
- [ ] **The `production` environment, under Settings, then Environments, then New environment:**
  - Name: `production`.
  - Required reviewers: yourself. Leave **Prevent self-review** off.
  - Deployment branches and tags: **Selected branches and tags**, with the branch `main` and the tag pattern `v*`.
- [ ] **Environment secrets on `production`.** Add these now; the others come with steps 5 and later:

  | Secret (*provisional*) | Value |
  |-|-|
  | `DEPLOY_SSH_KEY` | The whole contents of the private key file `passel-deploy`, including its first and last lines |
  | `ANDROID_KEYSTORE_BASE64` | The keystore, base64-encoded (below) |
  | `ANDROID_KEYSTORE_PASSWORD` | The store password from `SECRETS.txt` |

  To base64-encode the keystore in PowerShell, where the file is:

  ```powershell
  [Convert]::ToBase64String([IO.File]::ReadAllBytes("$PWD\passel-release.p12")) | Set-Clipboard
  ```

- [ ] **Repository variables, under Settings, then Secrets and variables, then Actions, then Variables:**

  | Variable (*provisional*) | Value |
  |-|-|
  | `ANDROID_KEY_ALIAS` | `passel-release` |
  | `DEPLOY_USER` | `passel-deploy` |

The repository rule that only you merge to `main` is set in milestone 3, once `main` exists on GitHub.

## Step 3: the Google Cloud project

Decisions [0003](../decisions/0003-one-origin.md), [0005](../decisions/0005-sign-in-providers.md) and [0012](../decisions/0012-fcm-authentication.md).

- [ ] **Create the project** at console.cloud.google.com/projectcreate:
  - Name: `Passel`. Project id: `passel-link`, or the closest that's free.
  - Location: **No organization**. This is what lets the server use a service-account key (0012). If the console doesn't offer it, sign in with a personal Google account, not a Workspace one.
  - **Send to Claude:** the project id.
- [ ] **The consent screen,** under Google Auth Platform, then Branding and Audience:
  - App name: `Passel`. User support email and developer contact: your address.
  - Logo: `resources/icon-128.png`, optional now. A logo triggers brand verification at publishing time.
  - App home page: `https://passel.link`. Privacy policy: `https://passel.link/privacy`, which goes live in milestone 3. Terms: `https://passel.link/terms`.
  - Authorised domain: `passel.link`.
  - Audience: **External**, status **Testing**. Add your own Google account as a test user.
  - Data access (scopes): `openid`, `.../auth/userinfo.email`, `.../auth/userinfo.profile`. Nothing else, so no verification beyond branding is needed.
- [ ] **OAuth client 1: web.** Under Clients, then Create client:
  - Type: **Web application**. Name: `Passel web`.
  - Authorised JavaScript origins: `https://passel.link`.
  - Authorised redirect URIs: none. The web app gets an ID token from Google Identity Services in the page.
  - Local development signs in with the `Dev <user>` scheme, so no `localhost` origins are needed.
  - **Send to Claude:** the client id. It also becomes the repository variable `GOOGLE_WEB_CLIENT_ID` (*provisional*). The Android app uses this same id as its server client id.
- [ ] **OAuth client 2: the extension.**
  - Type: **Web application**, not "Chrome extension": the extension signs in with `chrome.identity.launchWebAuthFlow`, which needs a redirect URI. Name: `Passel extension`.
  - Authorised redirect URIs: `https://eianfkdfjnjfaampejhlkkhmepenfban.chromiumapp.org/`
  - The Chrome Web Store assigns its own item id when the extension is first uploaded. At that point add a second redirect URI with the store's id, or set the store's public key as the manifest `key`. Milestone 3 handles this.
  - **Send to Claude:** the client id, as the variable `GOOGLE_EXTENSION_CLIENT_ID` (*provisional*).
- [ ] **OAuth client 3: Android.**
  - Type: **Android**. Name: `Passel Android (upload key)`.
  - Package name: `link.passel.app`.
  - SHA-1: `B2:FC:E7:8E:E2:D5:7C:81:ED:00:70:2A:93:6F:C7:E1:B3:85:D4:58`
  - **Later, after the first Play upload:** Play App Signing re-signs the app with Google's own key. Add a second Android client with the **app signing key's** SHA-1, from Play Console, under Test and release, then App integrity. Without it, sign-in fails in the Play build only.

## Step 4: Firebase

[Decision 0012](../decisions/0012-fcm-authentication.md).

- [ ] **Add Firebase** at console.firebase.google.com: Add project, then choose the existing Google Cloud project `passel-link`. Turn **off** Google Analytics.
- [ ] **Register the Android app,** under Project settings, then General, then Add app, then Android:
  - Package name: `link.passel.app`. Nickname: `Passel`.
  - SHA-1: the same as step 3 (optional for FCM).
  - Download `google-services.json`, but **don't commit it**. Its values go to CI as variables, and the file is written at build time ([Gotchas](https://github.com/Invex-Games/passel/blob/main/AGENTS.md#gotchas) in AGENTS.md).
  - **Send to Claude**, from that file: `project_info.project_number`, `project_info.project_id`, `client[0].client_info.mobilesdk_app_id` and `client[0].api_key[0].current_key`. They become variables (*provisional*): `FIREBASE_PROJECT_NUMBER`, `FIREBASE_PROJECT_ID`, `FIREBASE_ANDROID_APP_ID` and `FIREBASE_ANDROID_API_KEY`. These are public identifiers, not secrets.
- [ ] **Check the FCM API:** under Project settings, then Cloud Messaging, "Firebase Cloud Messaging API (V1)" shows as **Enabled**. The legacy API stays off.
- [ ] **The service account,** in the Google Cloud console, under IAM and Admin, then Service accounts, then Create:
  - Name: `passel-fcm`.
  - Role: **Firebase Cloud Messaging API Admin** (`roles/firebasecloudmessaging.admin`). No other role.
  - Under Keys, then Add key, then JSON, download the key. Put it in the password manager now. Milestone 3 says where it goes on the server, as a root-only Compose secret. **It never goes into GitHub.**
  - Set a yearly reminder to rotate it.

## Step 5: Tailscale

The deploy path from [the proof-of-concept notes](../poc-notes.md): CI joins the tailnet as a short-lived `tag:ci` node that may reach only port 22 on the server.

- [ ] **The server is on the tailnet.** Note its Tailscale IPv4 address, `100.x.y.z`. Under Machines, choose **Disable key expiry** for it, or it drops off the tailnet after 180 days.
- [ ] **The access policy,** under Access controls. Merge the following into the policy file, replacing `100.x.y.z` with the server's address:

  ```jsonc
  {
    "tagOwners": {
      "tag:ci": ["autogroup:admin"]
    },
    "hosts": {
      "passel-server": "100.x.y.z"
    },
    "grants": [
      // CI runners may reach the server's SSH port, and nothing else
      { "src": ["tag:ci"], "dst": ["passel-server"], "ip": ["tcp:22"] }
    ]
  }
  ```

  **Check the existing rules first.** If the policy still has the default allow-all rule (`"src": ["*"]` to `"dst": ["*"]`), that rule also lets `tag:ci` reach every device and port. Replace `*` as the source with `autogroup:member`, so tagged CI nodes get only the grant above. Use the policy editor's **Preview rules** to confirm `tag:ci` reaches only `passel-server:22`.
- [ ] **The CI credential,** under Settings, then Trust credentials, then Credential. Decided by the owner on 17 December 2026: **OpenID Connect, not an OAuth client**, so no Tailscale secret is stored anywhere. GitHub proves the workflow's identity to Tailscale.
  - Type: **OpenID Connect**. Issuer: **GitHub**. Subject: `repo:Invex-Games@198513248/passel@1473189392:environment:production` (the repository uses GitHub's immutable subject, so the owner and repository appear with their numeric ids; `gh api repos/Invex-Games/passel/actions/oidc/customization/sub` shows `use_immutable_subject` true), so only jobs in the `production` environment can join.
  - Scope: **Auth Keys**, write, with tag `tag:ci`. No other scope.
  - Add two **environment variables** on `production`: `TS_OAUTH_CLIENT_ID` (the client id) and `TS_AUDIENCE` (the audience). Neither is a secret. The deploy job needs `permissions: id-token: write` and passes both to `tailscale/github-action`.
- [ ] **The server's SSH host key,** from any machine on the tailnet, as GitHub variables (*provisional*):
  - Run `ssh-keyscan -t ed25519 100.x.y.z` and set the whole output line as `DEPLOY_KNOWN_HOSTS`. Or build it on the server from `/etc/ssh/ssh_host_ed25519_key.pub` as `100.x.y.z ssh-ed25519 <key>`, without the comment, which holds the server's name.
  - Set `100.x.y.z` itself as `DEPLOY_HOST`.

## Step 6: the store accounts

[Decision 0008](../decisions/0008-android-distribution.md). Start these early: verification takes days.

- [ ] **Play Console developer account** at play.google.com/console/signup ($25 once). Choose the account type carefully:
  - **Personal:** needs government ID. A new personal account must run a **closed test with at least 12 testers for 14 continuous days** before it can publish to production. Plan for it: milestone 3 then needs 12 testers, a two-week wait, or both.
  - **Organisation:** needs a D-U-N-S number for the organisation and its verification, but has no closed-test requirement.
  - **Send to Claude:** which type, and the developer account's name as it will show on the store.
- [ ] **Chrome Web Store developer account** at chrome.google.com/webstore/devconsole ($5 once). The Google account needs 2-step verification. Set the publisher name and contact email; a verified contact email is required before publishing. Chrome doesn't let extensions script the Chrome Web Store, so Claude in Chrome can't help here: every step in this dashboard, including the first upload, is the owner's.

## Step 7: DNS

[Decision 0003](../decisions/0003-one-origin.md): one origin, so `api.passel.link` isn't needed.

- [ ] At the DNS host for `passel.link`:

  | Type | Name | Value | TTL |
  |-|-|-|-|
  | `A` | `passel.link` (the apex, often written `@`) | The server's public IPv4 address | 300 |
  | `AAAA` | `@` | The server's public IPv6 address, only if it has one Caddy listens on | 300 |
  | `CNAME` | `www` | `passel.link.` | 300 |
  | `CAA` | `@` | `0 issue "letsencrypt.org"` | 3600 |

  Caddy gets certificates for both names once milestone 3 puts its site block in place. Until then, the records point at a server that doesn't answer for `passel.link`, which is harmless. Raise the TTLs to 3600 once deploys are stable.
- [ ] Check with `nslookup passel.link` and `nslookup www.passel.link`.

## Step 8: email forwarding

[Decision 0010](../decisions/0010-privacy-and-deletion.md).

- [ ] **Sign up at [Forward Email](https://forwardemail.net) on the Enhanced Protection plan (US$3 a month).** GoDaddy no longer forwards email for free, and Forward Email's free plan refuses `.link` domains, which are widely used for spam. Store the password in your password manager and turn on two-factor authentication.
- [ ] **Add `passel.link` in the dashboard,** then add the records it asks for at GoDaddy, each with TTL 1 hour:
  - `MX @ mx1.forwardemail.net` and `MX @ mx2.forwardemail.net`, both priority 0. They don't conflict with step 7's records, which are A, CNAME and CAA only.
  - `TXT @ forward-email-site-verification=<the code the dashboard shows>`.
  - `TXT @ v=spf1 include:spf.forwardemail.net -all`. Nothing else sends mail as `passel.link`.
- [ ] **Under Mailboxes, create `privacy` and `abuse`,** each forwarding to your own mailbox, with IMAP storage off. Delete the `*` catch-all that Forward Email creates, so mail to any other address bounces instead of bringing in spam.
- [ ] Send a test message to each address from another account, and check that both arrive.

## Step 9: Azure Blob Storage for backups

[Decision 0009](../decisions/0009-backups.md).

- [ ] **The storage account,** in the Azure portal, under Storage accounts, then Create:
  - Subscription: yours. Resource group: new, `passel`. Region: the one nearest the server, for example **Australia East**.
  - Name: `passelbackups`, or the nearest free name (3 to 24 lowercase letters and digits).
  - Primary service: Azure Blob Storage or Azure Data Lake Storage Gen 2. Primary workload: **General purpose** ("Backup and archive" leans to cooler tiers, and restic reads its index often). Performance: **Standard**. Redundancy: **LRS**, which you have to choose, since the portal suggests RA-GRS.
  - Advanced:
    - Require secure transfer: on. Minimum TLS: 1.2.
    - **Allow enabling anonymous access on individual containers: off.**
    - Default access tier: **Hot**.
    - Enable hierarchical namespace: off.
  - Data protection: turn on **soft delete for blobs, 7 days**, so a mistaken or malicious prune can be undone for a week. Leave versioning off: restic writes new objects rather than overwriting them.
- [ ] **The container:** under Data storage, then Containers, then add `restic`, with access level **Private**.
- [ ] **The SAS token,** scoped to that container and revocable:
  1. In the container, under Settings, then Access policy, add a stored access policy:
     - Identifier: `restic`.
     - Permissions: Read, Add, Create, Write, Delete and List.
     - Expiry: one year from today.
  2. Under Shared access tokens, choose signing method **Account key** and stored access policy `restic`. Allowed protocols: **HTTPS only**. Then Generate.
  3. Copy the **Blob SAS token**, which starts `sp=` or `si=`.
  - Revoking it later means deleting or changing the `restic` policy. Set a reminder to renew it before it expires, or backups stop: renewing means moving the policy's expiry a year on. The token names the policy, so it doesn't change.
- [ ] **The restic password:** generate a long random one in the password manager, at least 32 characters. Without it the backups can't be read, so it needs the offline copy too.
- [ ] **Into the password manager,** for milestone 3, which puts them in the server's root-only `/opt/passel/backup.env` and never in GitHub ([Backups and restore](../backups.md#the-owners-one-time-setup)):

  | restic variable | Value |
  |-|-|
  | `AZURE_ACCOUNT_NAME` | The storage account name |
  | `AZURE_ACCOUNT_SAS` | The Blob SAS token |
  | `RESTIC_REPOSITORY` | `azure:restic:/` |
  | `RESTIC_PASSWORD` | The password above |

## After milestone 4: the API's signing key

Not one of 0014's steps: Google sign-in added it on 20 December 2026.

- [ ] **The access token signing key,** before approving the first deploy with Google sign-in ([Deploying Passel](../deploying.md#google-sign-in)):
  - Generate it on the server: `openssl rand -base64 48`.
  - Add it to `/opt/passel/.env` as `PASSEL_AUTH_SIGNING_KEY=<that value>`, then update the server's files with `install.sh`, in that order.
  - Put it in the password manager. It never goes into GitHub or the repository.
  - The Google client ids need nothing on the server: they are public, and in the API's `appsettings.json`.

## When you're done

Tell Claude which steps are done, and paste the values marked **Send to Claude**: the project id, the two OAuth client ids, the four Firebase values, and the Play account type. Milestone 2 starts after that. It needs only steps 2 to 4's public values: everything runs locally, with the `Dev <user>` sign-in. Steps 5 to 9 are only needed by milestone 3, but doing them now means milestone 3 doesn't wait on store verification.
