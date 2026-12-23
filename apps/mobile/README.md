# Passel for Android

The Flutter app: Google sign-in, the feed, newest first and live, a sheet to send a link, a note or a file, which text or files shared from another app open, saving and opening the files that arrive, with a small picture on the card of each image, deleting any item from every device, notifications of what is sent from other devices, a device list that signs other devices out, and an account page that deletes the account. It is built against the API contract in [docs/api](../../docs/api/), and themed from the design tokens in `packages/ui`.

## Build and test

From the repository's root, after `dotnet atom SetupDevEnvironment`:

| Target | What it does |
|-|-|
| `dotnet atom TestMobile` | Checks formatting, runs `flutter analyze`, and runs the unit and widget tests |
| `dotnet atom BuildMobile` | Builds the debug APK into `build/app/outputs/flutter-apk/`. Needs a JDK (17 or later) and the Android SDK |
| `dotnet atom TestMobileKotlin` | Runs the unit tests of the app's Kotlin code (`android/app/src/test/`) on the JVM, with no emulator. Needs JDK 21 or later and the Android SDK |
| `dotnet atom BuildMobileRelease` | Builds the release APK, signed with the release key, and verifies its signature. Needs the keystore in .NET user secrets ([Android releases](../../docs/android-releases.md#building-a-signed-apk-locally)) |

They skip when `PASSEL_SETUP_MOBILE=0`.

Releases are built and signed in CI and published on GitHub Releases, for Obtainium: [Android releases](../../docs/android-releases.md) covers installing and how a release is cut. The keystore is never in the repository: Gradle reads it from the environment that the Atom targets set, and without it a release build is unsigned.

## Run it

The app talks to the API's `http` endpoint, which the debug build may reach on `10.0.2.2` (the emulator's address for the host) and `localhost` only. These build values configure it:

| `--dart-define` | Default | What it sets |
|-|-|-|
| `PASSEL_API_URL` | `http://10.0.2.2:5080` | The API's origin |
| `PASSEL_GOOGLE_SERVER_CLIENT_ID` | None | The Google web client's id, which turns on Google sign-in ([Signing in](#signing-in)) |
| `PASSEL_DEV_USER` | `dev` | The user in `Authorization: Dev <user> <device>`, when the build has no Google client id |
| `PASSEL_DEV_DEVICE` | `android` | The device in `Authorization: Dev <user> <device>`, so a debug build is a device of its own and can be pushed to ([Push and devices](#push-and-devices)). Empty sends `Dev <user>` alone, with no device |
| `PASSEL_DYNAMIC_COLOR` | `true` | `false` shows the brand palette instead of the wallpaper's colours |
| `PASSEL_ERROR_REPORTS` | `true` in a release build, `false` otherwise | Whether the app reports its unhandled errors to the API ([Error reports](#error-reports)) |
| `PASSEL_FIREBASE_APP_ID`, `PASSEL_FIREBASE_API_KEY`, `PASSEL_FIREBASE_SENDER_ID`, `PASSEL_FIREBASE_PROJECT_ID` | None | The Firebase options, all four or none, which turn on push ([Push and devices](#push-and-devices)) |

With `dotnet aspire run` going in the repository's root, which puts the API on the host's port 5080, start an emulator and run the app with the defaults:

```
flutter run
```

Without Aspire, [`tool/stub_api.dart`](tool/stub_api.dart) stands in for the API, in memory, on the same port:

```
dart run tool/stub_api.dart --seed 60
flutter run
```

`--devices 3` gives the development user three made-up devices of other clients, so the device list has something to show and sign out. The stub reads `Dev <user> <device>` as the API does, takes the debug build's push token, and logs the devices a send would push to, without sending anything to FCM.

It takes files too, in memory, and these options make it refuse or slow them:

| Option | What it does |
|-|-|
| `--storage <MB>` | Each user's room for files, 1024 by default, lowered to meet a full one |
| `--refuse-uploads <refusal>` | Answers every upload with `file-too-large`, `storage-full`, `server-storage-full` or `too-many-requests`, before reading it |
| `--upload-rate <KB/s>`, `--download-rate <KB/s>` | Slows an upload or a download down, to see its progress and cancel it |
| `--lose-sends <n>` | Stores that many sends of a file, then cuts the connection instead of answering |

## Signing in

The app signs in with Google and then talks to Passel with Passel's own tokens, as [the contract](../../docs/api/README.md#google-sign-in) says. `lib/auth/` holds it.

- **Which scheme:** a build with `PASSEL_GOOGLE_SERVER_CLIENT_ID` signs in with Google. A debug or profile build without it keeps the development scheme, `Authorization: Dev dev android` unless told otherwise, with no sign-in page, for the emulator against `http://10.0.2.2:5080`. A release build without it shows "Not set up" and never falls back to the development scheme, which `passel.link` refuses anyway.
- **The client id** is the web client's, the `GOOGLE_WEB_CLIENT_ID` repository variable ([0014](../../docs/decisions/0014-owner-only-steps.md)), which `PublishApk` and `BuildMobileRelease` pass as `--google-web-client-id` ([Android releases](../../docs/android-releases.md)): Google's Android sign-in calls it the server client id, and it is the ID token's audience. The Android OAuth client is matched by the package name and the signing key's SHA-1, which is the release key's, so a debug-signed build can't finish a real Google sign-in. No `google-services.json` is needed, and none goes in the repository.
- **Sign-in:** `google_sign_in`, through Android's Credential Manager, with a new nonce for every sign-in: 16 random bytes in hex, set with `initialize` before each `authenticate`. The ID token and the nonce go to `POST /api/auth/google`.
- **"Passel is full":** a 403 whose problem `type` is `https://passel.link/problems/full` shows the "Passel is full" page with the API's `detail`. Nothing is kept, and the person can try another Google account.
- **The tokens:** the refresh token and the user are in the platform's secure storage (`flutter_secure_storage`, with a key in the Android Keystore), and the access token in memory only. The app is left out of Android's backups (`android:allowBackup="false"`). On Android 12 and later that flag doesn't stop a device-to-device transfer, so the store's two files, `FlutterSecureStorage.xml` and `FlutterSecureKeyStorage.xml` in `shared_prefs`, are excluded from cloud backup and transfer alike by `res/xml/data_extraction_rules.xml`, and from older versions' backups by `full_backup_content.xml`. A copy couldn't be decrypted anyway, since its key stays in this device's Keystore. A store that can't be read counts as signed out, and the next sign-in writes over it.
- **Refreshing:** the API client (`HttpPasselApi`) asks `AuthController` for the `Authorization` header of every request. The access token is refreshed when it has less than a minute left, timed by a monotonic clock rather than the wall clock, and after a 401, when the request is sent once more. One refresh runs at a time and every caller waits on it; a 401 for an access token another request already replaced doesn't refresh again. The new refresh token is stored before the new access token is used.
- **Signed out** only by a 401 from refresh: the refresh token expired, was reused, or was signed out elsewhere. A network failure, a server fault or a 429 keeps the session, and the request fails as any other would.
- **Rate limits** ([the contract](../../docs/api/README.md#rate-limits)): a 429 keeps its `Retry-After`, held between a second and ten minutes, or a minute when it has none, and the app writes its own message with the wait.
  - **A refresh refused with 429** keeps the refresh token. Until `Retry-After` has passed, no refresh is sent: a request keeps the access token it has while that token lasts, as it may when it was refreshed early, inside the minute, and otherwise fails at once with a 429 and the wait that is left, so a send never sits past its own timeout and then goes out after the user has given up on it. The first request after the wait sends the next refresh, one for every caller as always; when nothing else asks sooner, that is the event stream's reconnect.
  - **A sign-in refused with 429** shows the sign-in page again with the wait.
  - **The event stream** waits at least `Retry-After` before its next attempt, even past the reconnect's 60-second cap, with the jitter on top. The first page a `resync` fetches is fetched again no sooner than `Retry-After` either.
- **The event stream** ends when its access token expires. That is a normal close: the feed reconnects after the `retry:` delay, and the next attempt refreshes first, or, when the server refuses the token sooner than the app expected, after the 401. `test/feed_reconnect_test.dart` runs the feed, the sign-in and the API client together over a fake server to show it.
- **Signing out**, from the feed's menu, forgets the tokens here at once, then signs the installation out at the API and forgets the Google account chosen, best effort. The feed and its stream belong to one session and start again with the next: the app closes the stream itself, and the server ends it too once the sign-out reaches it.

## Deleting the account

Play needs account deletion in the app ([0010](../../docs/decisions/0010-privacy-and-deletion.md)). The feed's menu opens the account page, which names who is signed in, points to the web app at `passel.link` for export, which the app doesn't do itself, and deletes the account. `lib/account/account_deletion.dart` holds the rules, and `lib/ui/account_screen.dart` the page.

- **Confirmed first:** the delete button opens a dialog, and only its own Delete button sends `DELETE /api/me` ([the contract](../../docs/api/README.md#deleting)). Dismissing it, or "Keep my account", sends nothing, and a second tap while one runs sends nothing either.
- **The id** is the signed-in user's, from the sign-in, never asked for again with the same token, which would always match and defeat the API's guard against a request meant for another account.
- **A 204** forgets the tokens in secure storage and the Google account chosen, closes the account page and the feed with the session, and shows "Your account is deleted". Done goes on to the sign-in page. Nothing signs in again on its own: the same Google account would create a new, empty account.
- **A 400** means the id isn't the caller's account: nothing was deleted, the session stays, and the page says so.
- **A network failure or a server fault** keeps the session and lets the user try again. A request that went out and had no answer, or a server fault, may have deleted the account anyway, while any other answer, such as a 404 or a 415, deleted nothing. After such a doubtful attempt, until the session ends, a refresh the API refuses counts as done, as the contract says for a retry: from the retry itself, or from the feed reconnecting to its ended stream. A failure to get the credentials first, before anything was sent, adds no such doubt.
- **A 401** has been through a refresh first. When the API refuses the refresh while a deletion is on its way, or after a doubted one, the account is gone and the deleted page shows; otherwise it is only a sign-out, since the session may have ended another way. A 401 the refresh got past leaves the session as it was and says nothing was deleted.
- **The account's streams end** when it is deleted, so the feed's refresh may be refused before the 204 is read. That shows the deleted page at once, and the 204, even one that lands after Done, changes nothing. A 204 from an earlier session never touches a later one.
- **Only with Google sign-in:** under the development scheme the user's id is its name, not the API's id, so the menu has no account page.

## Push and devices

New items reach the phone through FCM, as data-only pushes with no content ([0018](../../docs/decisions/0018-devices-and-push.md), [the contract](../../docs/api/README.md#devices-and-push)). `lib/push/` holds it, and `lib/ui/devices_screen.dart` the device list.

- **The Firebase options** are four build values, the repository variables `FIREBASE_ANDROID_APP_ID`, `FIREBASE_ANDROID_API_KEY`, `FIREBASE_PROJECT_NUMBER` and `FIREBASE_PROJECT_ID` ([0014](../../docs/decisions/0014-owner-only-steps.md)), which `PublishApk` passes as `--firebase-android-app-id`, `--firebase-android-api-key`, `--firebase-project-number` and `--firebase-project-id`; `BuildMobile` and `BuildMobileRelease` take them too. `android/app/build.gradle.kts` reads them from the build's `--dart-define` values and writes them as the string resources the google-services plugin would, so Firebase starts with the process and a push can wake an app that isn't running. Neither `google-services.json` nor flutterfire's generated files are needed, and `.gitignore` keeps them out. Some but not all four fails the build.
- **Without them** push is off: the app never starts Firebase and sends no token, and everything else works. A build whose Firebase can't start, or that FCM gives no token, such as a phone without Google Play services, runs the same way.
- **At each session's start** the app describes its device (`PUT /api/devices/current`, with the name the user gave the phone in Android's settings, or its maker and model) and keeps the device id it is given, in secure storage beside the session. It waits for that write, so that no push comes before the id, and then sends FCM's token (`PUT /api/devices/current/push`), on every start of the app, and again each time FCM rotates it, one upload at a time and always the newest token. A 403 means the session has no device, as under `Dev <user>` with no device, so nothing more is sent. Other failures, FCM's own included, are tried again with backoff from 30 seconds to 30 minutes, and at once when the app comes back to the foreground. `PushRegistration` in `lib/push/push_registration.dart` holds the rules.
- **At the session's end**, however it ends (signing out here, from another device, a refused refresh, or deleting the account), the stored device id is forgotten at once, then the list of deleted items, and FCM's token is deleted on the phone, so the next session gets a new one. The API deletes its copy when it signs the installation out. An app that starts signed out forgets the same way a device an earlier run left, such as one whose session couldn't be stored, which the API was never told to sign out.
- **A push in the background**, or with the app not running, goes to `lib/push/background.dart`, in an isolate of its own. A push whose `deviceId` isn't the stored one, meant for an earlier sign-in, is dropped. Otherwise it shows a notification that names only the kind ("New note", "New file"), in the "New items" channel, one per item, and opening it opens the feed, closing anything open over it. It doesn't fetch the item: only the main isolate holds the access token, and a refresh from the background isolate would rotate the refresh token under it, which the API takes for a stolen token and signs the installation out.
- **A push in the foreground** shows nothing: the feed's live stream brings the change. If the stream is waiting to reconnect, it reconnects at once, for a deletion as for a new item, unless it is waiting out a 429's `Retry-After`. The app listens from its start and, until the API has answered with this session's device, checks a push against the stored one: a phone that was off may get what FCM kept for it just as the app opens.
- **Opening Passel** clears its notifications of new items, all of them, since the feed shows the items. Every way of opening it counts: the launcher, the recent apps, a tap on one of the notifications, unlocking the phone with Passel in front, and a share from another app, whose sheet opens over the feed. So does opening it signed out. The app looks for them when it starts and each time it comes to the front, so those that an earlier run showed go too. They are the ones with no tag in the "New items" channel. Android 7 has no channels, and there the app goes by the id of the only other notification with no tag, the progress of files on their way, which stays. The list of deleted items stays as well. A live stream that is waiting to reconnect does so at once, as for a push in the foreground, so that the feed soon has what the notifications told of.
- **A push that comes just as Passel opens** may be with the background isolate already, and then its notification shows for a moment. That isolate tells the main one of each notification it has shown (`lib/push/shown_items.dart`), and the main one takes it away if Passel is in front. Otherwise it stays, and the next opening finds it.
- **A deleted item's notification** goes away, by the id it was shown with, whichever way the phone learns of the deletion: a push, in the background or not; `item-deleted` on the open app's live stream; or this phone's own deletion, once the API confirms it. An item the feed only [takes for deleted](#deleting-an-item) keeps its notification until one of those says so or Passel is opened, unless its deletion was asked for on this phone, which the API never pushes back here. The notifications of files on their way have ids or tags of their own, and stay. `lib/push/item_notifications.dart` holds the rules for both isolates.
- **A deletion that comes first:** neither the API nor FCM promises an order, so the app remembers the deleted items it was told of and shows nothing for them. `lib/push/deleted_items.dart` keeps each as an empty file named by the item's id, in the app's private storage and out of backups. The main isolate and the background one can so add at the same time, where a list written back whole would lose one's addition to the other's. Adding an id drops those older than 30 days, which it looks for at most once a day in each run, since FCM keeps a message for at most four weeks. Past 500 ids it drops the oldest, down to 400. A deletion is written down before its notification is taken away, and a new item is looked up both before and after its notification is shown, so nothing is left when the two happen at once. When the list can't be read, the notification shows.
- **When the phone sleeps,** a deletion waits. On Android 8 and later firebase_messaging hands a push of normal priority, which a deletion has, to Android's job scheduler. In Doze the job waits until the phone wakes or Android lets jobs run for a while. The jobs of an app that is seldom opened also have a quota.
- **The notification permission** (Android 13 and later) is never asked for at launch. Once pushes reach the phone and notifications are off, the feed shows a card, "Know when something arrives", whose Turn on asks for it; Not now hides the card for good. The device list says whether notifications are on, with a Turn on of its own; once Android has stopped asking, it points to Android's settings.
- **The device list**, from the feed's menu, lists every device signed in to the account, most recently seen first: its name, or its kind until it has one, and when it was last seen, which lags real use by up to 15 minutes, so anything newer is "Active now". This device is marked. Any other can be signed out, after a confirmation, with `DELETE /api/devices/{id}`, where a 404, a device already gone, counts as done. This device signs out from the feed's menu.
- **In a local run** the debug build signs in as `Dev dev android`, a device of its own that the API creates on its first request, so it registers its token and is pushed to when the web app or the extension, signed in as plain `Dev dev`, sends ([Running locally](../../docs/running-locally.md)). The API pushes only with an FCM service account key. A development device signed out from another device comes back, new and with no token, on its next request; the app sends its token again at its next start.
- **Not checked on a phone:** a real FCM delivery needs the API's service account key, so the tests drive the background handler and the registration against fakes. An emulator image that allows `adb root` can be handed a push without the key, from the app's own receiver on: the broadcast that Google Play services sends, `com.google.android.c2dm.intent.RECEIVE`, to the package `link.passel.app`, with the push's `data` as string extras and `google.original_priority` as `high` or `normal`. The build needs four Firebase options, which can be made up.

## Sending

The send sheet sends a **link** when its text, trimmed, is one absolute `http` or `https` URL the API takes, and a **note**, exactly as typed, otherwise: words around a URL, two URLs, or a URL the API would refuse. Its heading says which, as the text changes. `Outgoing.fromText` in `lib/api/outgoing.dart` holds the rule, which is the web app's too, but for a stricter host check that the web app has yet to take; its doc comment lists each check. A link typed into the sheet is sent with no title.

A send the API refuses with 429, past its 60 sends a minute, wasn't stored. The sheet keeps the text, and a shared link's title, and says how long to wait; the user sends it again, since nothing is sent on its own. A send held back by a refresh refused with 429 says so the same way.

A **file** is picked with the sheet's File button, or shared from another app: [Files](#files) covers how it is sent.

Passel is in Android's share sheet for everything (`ACTION_SEND` and `ACTION_SEND_MULTIPLE` of any type), so sharing a page from Chrome, a photo or several files opens the send sheet with it, for the user to send. When an app sends both files and text, such as a caption, the files are what is shared, and the text is left out. A share of plain text (`text/plain`) is the exception: its text is what is shared when all that comes with it is pictures, such as a link's preview, or files whose type Android can't tell.

- **The platform side:** `MainActivity` keeps the shared files, or the shared text and its subject, until Dart takes them, over the `link.passel.app/share` channel, so a share that starts the app waits for the feed. The activity is `singleTask`, so a share while the app runs goes to the running activity, through `onNewIntent`, rather than starting a second copy in the sharing app's task, and the activity tells Dart there is one to take. Back after sending returns to the app that shared.
- **The title:** an app may send a subject with the text, as Chrome sends a page's title. When the text is a link, the subject is its title, by the extension's rule for a tab's title (`linkTitle` in `lib/api/outgoing.dart`): null characters dropped, whitespace around it removed as the API counts whitespace, cut to 256 characters without splitting a surrogate pair, and none when nothing is left or it is only the URL again. The sheet shows the title as it will be sent, and only while the text is still the link that was shared: edited into another URL or a note, it has none. A note ignores the subject.
- **Read once:** an activity restored from saved state, or opened again from recents, doesn't share what it held a second time.
- **The newest share wins:** a share while the sheet is open replaces it, as if the sheet had been dismissed.
- **Signed out:** a share waits, through signing in, and opens the sheet once the feed is on screen. The sign-in page says there is one. `ShareInbox` in `lib/share/share_intents.dart` holds it for as long as the app runs.

Try it without another app: `adb shell am start -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT https://example.com --es android.intent.extra.SUBJECT Example -n link.passel.app/.MainActivity`. Share a file from Android's Files app or from Photos. With `am`, name its `content://` address twice, as `-d` and as `--eu android.intent.extra.STREAM`, and add `--grant-read-uri-permission`, since Android lends only the first.

## Files

Files are sent, saved and opened as [the contract](../../docs/api/README.md#files) and [0019](../../docs/decisions/0019-files.md) say. `lib/files/` holds the rules, and `PhoneFiles.kt` Android's side of them.

### Sending a file

- **No storage permission, and no copy.** Android's own picker (`ACTION_OPEN_DOCUMENT`) or the sharing app lends Passel each file as a `content://` address, read 256 KB at a time while it is uploaded. A share of anything else, such as a `file://` path or one of Passel's own files, is refused, since another app could use it to have Passel send what only Passel can read.
- **Too large:** the API takes 100 MB, counted in binary (104,857,600 bytes). The sheet marks a file over that and leaves it out before anything is uploaded. When the app it came from doesn't say how large it is, or says it wrong, the app finds out as it reads, and stops. Android's picker counts in decimal, so the largest file shows there as 105 MB.
- **The name** is the one the other app gives, made to fit the API's rules: the last part of a path, `_` for the characters the API refuses, and at most 255 characters, cut before the extension. `lib/files/file_names.dart` holds this and the rule for saved names.
- **One after another:** the files on their way are listed above the feed, each with its progress and a Cancel, which works until its bytes are up. The rest wait their turn.
- **Its own HTTP request.** `lib/api/upload_request.dart` writes the upload to a socket itself. The API refuses most uploads from their length alone, before reading them, and `dart:io`'s `HttpClient` loses such an answer: it goes on sending until the server closes the connection, and reports only that. The upload stops as soon as an answer is there, or when nothing has moved for 2 minutes, as long as the API waits.
- **A failed upload** stays in the list with the reason, and Start again uploads it from the beginning, since the API keeps nothing of it. With several, Try all again takes every one but those that the app can't tell about, below. Nothing is uploaded again on its own. A full 1 GB, a server with no room, a file too large and a rate limit each say so in their own words. A failure that isn't the file's own, such as a lost connection or a rate limit, fails the ones waiting behind it too.
- **When the upload arrived but the send failed**, Try again sends only the item, while the API keeps the upload, an hour. A send with no answer, or a server fault, may have arrived. The API sends an upload only once, and refuses it afterwards with a 400 for `uploadId`, so for 55 minutes after the upload that answer means the file is there, and it counts as sent. Until something settles it, the app goes on saying that the file may have arrived, also when trying again fails for another reason. After those 55 minutes the 400 could also mean that the upload expired, so the app says it can't tell, and uploads again only when the user, having looked in the feed, asks for it. If a file of the same name and size turns up in the feed within those 55 minutes, the app repeats the send once on its own, as the web app does: that file may be another device's, so only the API's answer settles it.

### Leaving the app

A file that is being sent, saved or fetched to open carries on when the user leaves Passel or the screen locks. Android cuts an app with nothing running in the foreground off from the network soon after it leaves the screen: on the emulator with Android 16, the API saw an upload's connection close about 9 seconds after Home. So meanwhile the app runs a foreground service, of the type `dataSync`. `lib/files/background_transfers.dart` holds the rules, and `Transfers.kt` and `TransferService.kt` Android's side of them.

- **Only while a file is on its way:** from the first one until there is none, across the whole queue, and never for the feed's live stream or a push. The service moves nothing itself. That it runs is what keeps the app going and on the network, and the file goes on as if the app were open. With the screen off the phone would still sleep between two parts of a file, so the service holds a wake lock, for 3 minutes each time something moves.
- **The live stream** stays open while the service runs, because Android gives the network to the whole app. That is also how a deletion or a sign-out on another device still stops a file. Once the service has ended, Android cuts the stream as before.
- **The notification** says what is on its way and how far it is, as in "Sending file 2 of 5", and opens Passel. It has a quiet channel of its own. With Passel's notifications off it doesn't show, and the files carry on all the same. No permission is asked for: Android grants the three in the manifest when the app is installed.
- **A file that fails while Passel isn't on the screen** is told by a notification, which goes when the user comes back, or once the file turns out to have arrived after all. One that gets through isn't told.
- **A file fetched to open** isn't opened while Passel isn't on the screen, since Android doesn't let an app in the background open another. Open then finds it there.
- **Android may refuse the service, or end it:** when the user has restricted Passel's battery use, and since Android 15 once the service has run for 6 hours of the last 24 without the user opening Passel. A file then needs Passel to stay open. The card of one being sent says so, and the screen stays on by itself. One that Android stops fails, says why, and offers to start again. When the service ends while Passel isn't on the screen, the app gives up what is on its way at once, while it can still tell the user.
- **Closing Passel**, as by swiping it away from the recent apps, stops the files. A notification says so, and nothing stays of a file that was being saved. Android's own list of active apps has a Stop that ends Passel without a word: then nothing is told, and what is left of a save is deleted at the next start.
- **Back** leaves the app while a file is on its way, as Home does, instead of closing it.

Android also has user-initiated data transfer jobs for this. On the emulator with Android 16 one did exactly as well as the service, but they exist only since Android 14, and the older versions would need the service as well.

### Saving and opening

- **Save** asks where with Android's own dialog (`ACTION_CREATE_DOCUMENT`), starting from the file's name, with `_` for the characters Android's file systems refuse, and at most 240 bytes long. The file is written as it arrives. One that doesn't arrive whole is deleted, also at the next start when the app was closed in between. Only where the chosen place doesn't tell correctly when the file last changed, or that it is empty, can an empty file stay behind. It might be the user's own, so the app treats the save as replacing a file, as below: one that stops before the app has begun to write there leaves the empty file, however much had arrived.
- **Replacing a file** the user already has, an empty one too, leaves the old one alone until the new one has arrived whole. Android can't swap one for the other, only empty the old one and write it again, so the new one waits in the app's cache, and for a moment the phone holds it twice. On the phone's own storage and its SD card, the app checks that the new one fits before it touches the old one. A copy that still fails after that leaves neither: what was written is deleted, also at the next start. The copy in the cache goes in every case.
- **When a file can't be deleted**, for example because a cloud drive can't be reached, the app tries again each time it starts. For that it keeps a note of the file, and Android's lasting permission to read and write it. The first try, when the save ends or at the start after it, deletes the file as it is. By a later one the user may have replaced or finished the file, so it is deleted only while its size and the time of its last change are what they were at the first try. The app stops trying, and gives the permission up, once the file is gone or has changed, once the permission is gone, once the user chooses the file to save to again, and after 50 tries. It also stops after the first try when it couldn't learn the size and the time then, because the chosen place doesn't tell them or can't be asked at all, and for a save that an older version of the app left unfinished. A part of a file can then stay behind, which is better than a whole one of the user's that goes.
- **Open** fetches the file into the app's cache and hands it to another app as a `content://` address that it may only read (`FileProvider`). A web page, an SVG image or an XML file opens as the text the API says it is ([0019](../../docs/decisions/0019-files.md)), from a copy with `.txt` added to its name, so that no browser runs what is in it. When Android knows no type for the file, it always shows its chooser, because Google Play services claims every such file as a wallet pass and then does nothing with it. An Android app (`.apk`) isn't fetched: Android's installer refuses an app without the permission to install others, and says nothing, so Passel says to save the file and open it from the Files app.
- **The copy goes** when another file is opened, when its item is deleted, when the session ends and when the app starts again, so opening the same file twice in a row fetches it once.

### Thumbnails

The card of an image shows a small picture of it, from `GET /api/items/{id}/thumbnail` ([the contract](../../docs/api/README.md#thumbnails)). `lib/files/thumbnails.dart` holds the rules, and `lib/ui/item_picture.dart` the picture.

- **The place for it** is 4:3, across the card and above the file's name, and the picture fills it, cropped from the centre. It is never taller than half of the app's window, whose height an open keyboard doesn't change: past that, as on a phone held sideways, it keeps the card's whole width and is half the window high. Until the picture arrives, and for good when there is none, the image icon stands there on a tonal surface, so the card is the same size with the picture and without it. The surface is behind a transparent picture too. The picture fades in, or appears at once with reduced motion. A screen reader hears the name, the type and the size, and nothing of the picture.
- **Which files:** any whose `mediaType` starts with `image/`. The API knows which formats have a picture, so the app keeps no list of them.
- **Only what is on the screen:** the app asks once the place for the picture is on the screen, for four at a time, and gives a request up when it leaves, when another page covers the feed and when the user leaves the app. The list builds its cards a little before they are on the screen, so being built isn't enough. During a fast scroll the app waits until the list slows down.
- **No picture:** after a 404, as for a HEIC photo, the app doesn't ask for that item again until it is started again. After a 429 it asks for no picture at all until `Retry-After` has passed. After any other failure, such as no answer or a server fault, it asks again when the card is next shown, never on its own.
- **In memory only,** and never on the phone's storage: 16 MB of pictures as they arrived, those shown longest ago going first, but never one that is on the screen. Each is decoded for its own card alone, no larger than it is shown, and that copy goes with the card. Flutter's own image cache isn't used, since it would hold a picture after its item is deleted.
- **Forgotten** as soon as the item leaves the feed: deleted here or on another device, missing from the first page after a reconnect, or gone with the older pages, which that page replaces. Signing out, deleting the account and signing in as another user forget them all.

### What is never kept or told

No file name, address or content goes into a log, an error report or a notification: `PhoneFiles.kt` answers a failure with a code alone, since an exception's own text may hold a name. Android's own apps do log the names of files shared or saved through them. Sending leaves no copy in the app, and signing out gives up what is on its way and deletes the copy that was opened.

## Deleting an item

Every card has a Delete button, for a link, a note or a file, which deletes the item from all of the user's devices with `DELETE /api/items/{id}` ([the contract](../../docs/api/README.md#endpoints)). `FeedController` in `lib/feed/` holds the rules, `lib/feed/item_deletions.dart` what each card shows meanwhile, and `lib/ui/item_deletion.dart` the button and the dialog. A screen reader hears what the button deletes, such as "Delete menu.pdf".

- **Confirmed first:** the button opens a dialog, and only the dialog's own Delete sends anything. Its Cancel has the focus, so Enter on a keyboard cancels.
- **Once at a time:** until the API answers, the card says "Deleting" and its button is off.
- **The item leaves the feed** when the API confirms, which a 404 does too, or when `item-deleted` arrives, whichever is first. So it leaves with the stream down as well, and a deletion the stream has announced counts as done however the request ends. The feed remembers the ids deleted during the session, so that no answer still on its way brings one back.
- **A deletion that fails** leaves the item, and its card says why, with a Try again that doesn't ask a second time. Before that, the app has tried a server fault, a lost connection or no answer within 30 seconds three times, since deleting is safe to repeat. The API doesn't limit deletions, so a 429 comes from refreshing the access token: the card says how long to wait, and nothing is sent again on its own.
- **Deleted elsewhere while the stream was down:** the first page that follows a `resync` has no gaps, so an item it lacks was deleted if the feed had it above one that the page still has, or if the page is the last. The one it was above must have come from a page too: two items that arrived live, sent from two devices at once, may be the other way round than in the API's order. An item taken for deleted that a later page still has comes back. Any item further down leaves the feed with the older pages, and only comes back with them if it still exists.
- **A file being saved or opened** stops once the item leaves the feed as deleted, not when the deletion is only asked for, though the API would let the download finish. Its card is gone, so a bar at the bottom of the feed says, for example, "Not saved: "menu.pdf" was deleted.", and nothing of the file stays, as with any that doesn't arrive whole. A file already saved whole is the user's own, and stays.
- **A 404 for a file** keeps the card, which says that Passel no longer has the file: it was deleted while the stream was down, or the server lost its bytes and the item is still there to delete.
- **The copy of an opened file** is deleted from the cache with its item. The app can miss that only when the item was deleted elsewhere while the stream was down and is further down than the new first page tells: then the copy goes as [any other does](#saving-and-opening).
- **Room for files:** the API gives a deleted file's room back at once, so the message for a full 1 GB says to delete files, and an upload started again after that fits.

## Error reports

A release build reports the app's unhandled errors to `POST /api/client-errors` ([the contract](../../docs/api/README.md#client-error-reports)), as the web app and the extension do. `lib/errors/` holds the reporter and its hooks, `FlutterError.onError` and `PlatformDispatcher.onError`, which `main` installs first. The handlers already set keep running, so errors still reach the log.

- **Only the error's type and its frames:** the message is the Dart type, such as `StateError`, or a fixed phrase for a value that isn't an `Error` or an `Exception`, never the error's own text, which may quote what the user typed. The stack keeps at most 30 frames as `#0      name (location)`, within the contract's 2,000 characters, and a location only in the app's own `package:passel/` files; any other is `[url]`. Names and types are readable because the release build isn't obfuscated.
- **The version** is the build's `--build-name` (`appBuildName`), or `0.0.0` when it doesn't fit the contract.
- **Sending:** with its own HTTP client and no `Authorization` header, at most 3 reports a minute, and each different error once. A report the API refuses, or that fails or takes over 15 seconds, is dropped, never retried; after a 429 nothing is sent until `Retry-After` has passed.
- **A debug build reports nothing** unless built with `--dart-define=PASSEL_ERROR_REPORTS=true`, which sends to the debug build's API, the emulator's host by default.

## Layout

| Path | What it holds |
|-|-|
| `lib/api/` | The items, what is sent and the link-or-note rule, the HTTP client and the server-sent events parser |
| `lib/auth/` | Google sign-in, Passel's tokens and refreshing them, and their secure storage |
| `lib/errors/` | The error reporter and its hooks |
| `lib/feed/` | The feed's state: resync, live events, paging, late responses, and deleting items |
| `lib/files/` | The files on their way, those being saved or opened, going on with both in the background, the pictures of images, the files' names, and the channels to `PhoneFiles.kt` and `Transfers.kt` |
| `lib/push/` | Registering for push, the background handler and its word to the main isolate, the notifications, the list of deleted items and what push keeps in secure storage |
| `lib/share/` | The text or files other apps share, from `MainActivity` |
| `lib/theme/` | The theme from the tokens (`passel_tokens.g.dart` is generated: don't edit it), and spring motion |
| `lib/ui/` | The sign-in and "Passel is full" pages, the feed screen, item cards with their pictures and the dialog that deletes one, the files on their way, the send sheet, the notification prompt and the device list |
| `test/support/` | Fakes of the API, its auth endpoints, Google, the token store, FCM, the notifications, the phone's files and Android's foreground service, driven step by step by the tests |
| `tool/` | The [stub API](#run-it) |
| `assets/fonts/` | Roboto Flex, under the SIL Open Font License |
| `docs/screenshots/` | The feed in the brand palette and in the wallpaper's colours, light and dark |
