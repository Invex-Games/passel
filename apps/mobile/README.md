# Passel for Android

The Flutter app: Google sign-in, the feed, newest first and live, a sheet to send a link or a note, which text shared from another app opens, and an account page that deletes the account. It is built against the API contract in [docs/api](../../docs/api/), and themed from the design tokens in `packages/ui`.

## Build and test

From the repository's root, after `dotnet atom SetupDevEnvironment`:

| Target | What it does |
|-|-|
| `dotnet atom TestMobile` | Checks formatting, runs `flutter analyze`, and runs the unit and widget tests |
| `dotnet atom BuildMobile` | Builds the debug APK into `build/app/outputs/flutter-apk/`. Needs a JDK (17 or later) and the Android SDK |
| `dotnet atom BuildMobileRelease` | Builds the release APK, signed with the release key, and verifies its signature. Needs the keystore in .NET user secrets ([Android releases](../../docs/android-releases.md#building-a-signed-apk-locally)) |

They skip when `PASSEL_SETUP_MOBILE=0`.

Releases are built and signed in CI and published on GitHub Releases, for Obtainium: [Android releases](../../docs/android-releases.md) covers installing and how a release is cut. The keystore is never in the repository: Gradle reads it from the environment that the Atom targets set, and without it a release build is unsigned.

## Run it

The app talks to the API's `http` endpoint, which the debug build may reach on `10.0.2.2` (the emulator's address for the host) and `localhost` only. These build values configure it:

| `--dart-define` | Default | What it sets |
|-|-|-|
| `PASSEL_API_URL` | `http://10.0.2.2:5080` | The API's origin |
| `PASSEL_GOOGLE_SERVER_CLIENT_ID` | None | The Google web client's id, which turns on Google sign-in ([Signing in](#signing-in)) |
| `PASSEL_DEV_USER` | `dev` | The user in `Authorization: Dev <user>`, when the build has no Google client id |
| `PASSEL_DYNAMIC_COLOR` | `true` | `false` shows the brand palette instead of the wallpaper's colours |
| `PASSEL_ERROR_REPORTS` | `true` in a release build, `false` otherwise | Whether the app reports its unhandled errors to the API ([Error reports](#error-reports)) |

With `dotnet aspire run` going in the repository's root, which puts the API on the host's port 5080, start an emulator and run the app with the defaults:

```
flutter run
```

Without Aspire, [`tool/stub_api.dart`](tool/stub_api.dart) stands in for the API, in memory, on the same port:

```
dart run tool/stub_api.dart --seed 60
flutter run
```

## Signing in

The app signs in with Google and then talks to Passel with Passel's own tokens, as [the contract](../../docs/api/README.md#google-sign-in) says. `lib/auth/` holds it.

- **Which scheme:** a build with `PASSEL_GOOGLE_SERVER_CLIENT_ID` signs in with Google. A debug or profile build without it keeps the development scheme, `Authorization: Dev <user>`, with no sign-in page, for the emulator against `http://10.0.2.2:5080`. A release build without it shows "Not set up" and never falls back to the development scheme, which `passel.link` refuses anyway.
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
- **Signing out**, from the feed's menu, forgets the tokens here at once, then signs the installation out at the API and forgets the Google account chosen, best effort. The feed, and its stream, which the server doesn't close on sign-out, belong to one session and start again with the next.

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

## Sending

The send sheet sends a **link** when its text, trimmed, is one absolute `http` or `https` URL the API takes, and a **note**, exactly as typed, otherwise: words around a URL, two URLs, or a URL the API would refuse. Its heading says which, as the text changes. `Outgoing.fromText` in `lib/api/outgoing.dart` holds the rule, which is the web app's too, but for a stricter host check that the web app has yet to take; its doc comment lists each check. A link typed into the sheet is sent with no title.

A send the API refuses with 429, past its 60 sends a minute, wasn't stored. The sheet keeps the text, and a shared link's title, and says how long to wait; the user sends it again, since nothing is sent on its own. A send held back by a refresh refused with 429 says so the same way.

Passel is in Android's share sheet for plain text (`ACTION_SEND` of `text/plain`), so sharing a page from Chrome, or text from any app, opens the send sheet with the text in it, for the user to send. Files aren't offered, because the API has no file kind yet.

- **The platform side:** `MainActivity` keeps the shared text and its subject until Dart takes them, over the `link.passel.app/share` channel, so a share that starts the app waits for the feed. The activity is `singleTask`, so a share while the app runs goes to the running activity, through `onNewIntent`, rather than starting a second copy in the sharing app's task, and the activity tells Dart there is one to take. Back after sending returns to the app that shared.
- **The title:** an app may send a subject with the text, as Chrome sends a page's title. When the text is a link, the subject is its title, by the extension's rule for a tab's title (`linkTitle` in `lib/api/outgoing.dart`): null characters dropped, whitespace around it removed as the API counts whitespace, cut to 256 characters without splitting a surrogate pair, and none when nothing is left or it is only the URL again. The sheet shows the title as it will be sent, and only while the text is still the link that was shared: edited into another URL or a note, it has none. A note ignores the subject.
- **Read once:** an activity restored from saved state, or opened again from recents, doesn't share its text a second time.
- **The newest share wins:** a share while the sheet is open replaces it, as if the sheet had been dismissed.
- **Signed out:** a share waits, through signing in, and opens the sheet once the feed is on screen. The sign-in page says there is one. `ShareInbox` in `lib/share/share_intents.dart` holds it for as long as the app runs.

Try it without another app: `adb shell am start -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT https://example.com --es android.intent.extra.SUBJECT Example -n link.passel.app/.MainActivity`.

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
| `lib/feed/` | The feed's state: resync, live events, paging, and late responses |
| `lib/share/` | The text other apps share, from `MainActivity` |
| `lib/theme/` | The theme from the tokens (`passel_tokens.g.dart` is generated: don't edit it), and spring motion |
| `lib/ui/` | The sign-in and "Passel is full" pages, the feed screen, item cards and the send sheet |
| `test/support/` | Fakes of the API, its auth endpoints, Google and the token store, driven step by step by the tests |
| `assets/fonts/` | Roboto Flex, under the SIL Open Font License |
| `docs/screenshots/` | The feed in the brand palette and in the wallpaper's colours, light and dark |
