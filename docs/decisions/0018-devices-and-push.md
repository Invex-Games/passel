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
- **Amended 23 December 2026:** the owner decided that deleting an item also takes its notification off the phone. While the app is closed only a push can reach it, so a deletion is now pushed as a new item is: after it is committed, to every other signed-in device with a token, and never to the device that deleted the item. The message carries the item's id and the device's, and not the kind, which the app has no use for. The app takes the notification away when that push arrives, and also when its live stream, or its own deletion, tells it first. The choices below were made while building it. They aren't the owner's decisions, and can change without a new record:
  - **Normal priority,** where a new item has high. [Google says](https://firebase.google.com/docs/cloud-messaging/android/message-priority) that FCM looks at seven days of each installation's high-priority messages, and may lower their priority when they don't lead to notifications. A deletion never does, so at high priority it could delay the pushes of new items. The cost is that a sleeping phone may get it only when it wakes.
  - **No time to live of its own,** so FCM keeps it for a phone it can't reach as long as it keeps a new item's push: up to [four weeks](https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-lifespan). A shorter one could end first, and the phone would then show a notification for an item that is gone.
  - **No collapse key.** With one shared by all deletions, a phone that was off would get only the last of them, and FCM [limits such messages](https://firebase.google.com/docs/cloud-messaging/throttling-and-quotas) to 20 at once and then one every three minutes. With one for each item, FCM keeps only four.
  - **Many deletions can crowd out new items, and that is accepted.** FCM [keeps 100 messages](https://firebase.google.com/docs/cloud-messaging/customize-messages/collapsible-message-types) for a phone it can't reach, and past that drops them all. A hundred sends did that before; now sends and deletions count together. Only notifications are lost, and the feed is right. For at most 100 users who delete by hand, one item at a time, that isn't worth another rule.
  - **Deletions give way in the API's own queue,** which holds 1,024 pushes and which all users share. Deletions have no rate limit, so a script that deletes thousands of items could fill it, and other users' new items would lose their pushes. So a deletion's push is dropped when the queue is half full. New items keep the other half, though their pushes may come late until the queue drains.
  - **The app remembers which items it was told are deleted,** and shows no notification for one of them, since a deletion can arrive before the item's own push. It keeps only the items' ids, on the phone and out of backups, and forgets them when the session ends.
  - **For 30 days, and at most 500.** FCM keeps a message for up to four weeks, so an id older than that has no push left to stop. The app drops such ids when it adds another, not on the day itself. FCM also keeps no more than 100 messages for a phone, so 500 leaves room for deletions the phone learns of without a push, such as its own. Past 500 the oldest go, down to 400. The cost of forgetting one too early is a notification that leads to nothing.
  - **When the app can't read what it remembers, it shows the notification.** One that leads to nothing is a smaller loss than a new item nobody hears of.
  - **On Android 8 and later the app may act on a deletion later than FCM delivers it,** and that is accepted. Android runs the work for a normal-priority message as a scheduled job, which waits while the phone is in Doze, and has a quota in an app that is seldom opened.
- **The development scheme has no device.** It signs in no installation, so it can list devices (none) but not describe one or set a token. A debug build tests push only when signed in with Google.
  - **Amended 22 December 2026:** `Authorization: Dev <user> <device>` (Development only) signs in as a device: an installation of the user, created on first use and the same for the same user and device, with no refresh token. So a debug build can set a push token and be pushed to. Plain `Dev <user>` still has no device. This is a development-only detail; the production design is unchanged.
