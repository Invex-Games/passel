# Passel for Android

The Flutter app: the feed, newest first and live, and a sheet to send a link or a note, which text shared from another app opens. It is built against the API contract in [docs/api](../../docs/api/), and themed from the design tokens in `packages/ui`.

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
| `PASSEL_DEV_USER` | `dev` | The user in `Authorization: Dev <user>` |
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

## Sending

The send sheet sends a **link** when its text, trimmed, is one absolute `http` or `https` URL the API takes, and a **note**, exactly as typed, otherwise: words around a URL, two URLs, or a URL the API would refuse. Its heading says which, as the text changes. `Outgoing.fromText` in `lib/api/outgoing.dart` holds the rule, which is the web app's too, but for a stricter host check that the web app has yet to take; its doc comment lists each check. A link typed into the sheet is sent with no title.

Passel is in Android's share sheet for plain text (`ACTION_SEND` of `text/plain`), so sharing a page from Chrome, or text from any app, opens the send sheet with the text in it, for the user to send. Files aren't offered, because the API has no file kind yet.

- **The platform side:** `MainActivity` keeps the shared text and its subject until Dart takes them, over the `link.passel.app/share` channel, so a share that starts the app waits for the feed. The activity is `singleTask`, so a share while the app runs goes to the running activity, through `onNewIntent`, rather than starting a second copy in the sharing app's task, and the activity tells Dart there is one to take. Back after sending returns to the app that shared.
- **The title:** an app may send a subject with the text, as Chrome sends a page's title. When the text is a link, the subject is its title, by the extension's rule for a tab's title (`linkTitle` in `lib/api/outgoing.dart`): null characters dropped, whitespace around it removed as the API counts whitespace, cut to 256 characters without splitting a surrogate pair, and none when nothing is left or it is only the URL again. The sheet shows the title as it will be sent, and only while the text is still the link that was shared: edited into another URL or a note, it has none. A note ignores the subject.
- **Read once:** an activity restored from saved state, or opened again from recents, doesn't share its text a second time.
- **The newest share wins:** a share while the sheet is open replaces it, as if the sheet had been dismissed.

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
| `lib/errors/` | The error reporter and its hooks |
| `lib/feed/` | The feed's state: resync, live events, paging, and late responses |
| `lib/share/` | The text other apps share, from `MainActivity` |
| `lib/theme/` | The theme from the tokens (`passel_tokens.g.dart` is generated: don't edit it), and spring motion |
| `lib/ui/` | The feed screen, item cards and the send sheet |
| `test/support/` | A fake of the API that follows the contract, driven step by step by the tests |
| `assets/fonts/` | Roboto Flex, under the SIL Open Font License |
| `docs/screenshots/` | The feed in the brand palette and in the wallpaper's colours, light and dark |
