# 0018: Devices and push notifications

- **Date:** 21 December 2026
- **Status:** Accepted
- **Settles:** What a push carries, which clients get one, and what a device is, for the Devices and Push tokens rows of the [API contract](../api/README.md#later)

## Context

The Android app can't hold a live event stream in the background, so a new item reaches it only when it is opened. FCM can wake it, but anything in an FCM message passes through Google. Every sign-in is already an installation with its own refresh token (0017), so there is one obvious thing to call a device.

## Decision

Decided by the owner on 21 December 2026:

- **Data-only pushes.** An FCM message carries no item content, only what the app needs to fetch the item: its id and kind. The app fetches the item over its own signed-in connection and shows a local notification. Google never sees what was sent, and the privacy policy says so.
- **Android only.** Push goes to the Android app through FCM HTTP v1, signed in as 0012's service account. The web app and the extension keep their live event streams.
- **Devices are installations.** A push token attaches to an installation. There is a device list, with each device's name, kind and when it was last seen. Any device can sign out any other of the same account, which revokes that installation. A send never notifies the installation it came from.

## Consequences

- **The contract** gains `/api/devices` ([API contract](../api/README.md#devices-and-push)). A device's id is its installation's session id, encoded like every public id, never the installation id, which is half its refresh tokens. A device describes itself (`PUT /api/devices/current`); until it does, its name and kind are `null`. "Last seen" is the last sign-in or refresh, so it lags real use by up to the 15 minutes an access token lasts.
- **Signing a device out from another** ends that device's open event streams at once, on every API instance, as deleting the account does. Signing out with the device's own refresh token, and a detected reuse, still leave an open stream to end when its access token expires, as 0017 says.
  - **Amended 22 December 2026:** signing out with the device's own refresh token, and a detected reuse, now end its open streams at once too, the same way.
- **One token, one installation.** An FCM token is kept on at most one installation, of any account, so a phone signed in to a second account stops getting the first one's pushes. Each message also names the device it is for, so the app can drop one meant for an earlier sign-in.
- **Push is optional.** With no service account key the API starts and runs as before, without push, and production logs one warning. The key is `PASSEL_FCM_SERVICE_ACCOUNT_KEY` in the server's `.env` ([Deploying](../deploying.md#push-notifications)), never in CI (0012).
- **Pushes are best effort.** They are sent in the background after the send is committed, so a send never waits for FCM. A push still queued when the API stops is lost; the item is in the feed either way.
- **The development scheme has no device.** It signs in no installation, so it can list devices (none) but not describe one or set a token. A debug build tests push only when signed in with Google.
  - **Amended 22 December 2026:** `Authorization: Dev <user> <device>` (Development only) signs in as a device: an installation of the user, created on first use and the same for the same user and device, with no refresh token. So a debug build can set a push token and be pushed to. Plain `Dev <user>` still has no device. This is a development-only detail; the production design is unchanged.
