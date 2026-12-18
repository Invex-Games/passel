# Passel for Android

The Flutter app: the feed, newest first and live, and a sheet to send a note. It is built against the API contract in [docs/api](../../docs/api/), and themed from the design tokens in `packages/ui`.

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

With `dotnet aspire run` going in the repository's root, which puts the API on the host's port 5080, start an emulator and run the app with the defaults:

```
flutter run
```

Without Aspire, [`tool/stub_api.dart`](tool/stub_api.dart) stands in for the API, in memory, on the same port:

```
dart run tool/stub_api.dart --seed 60
flutter run
```

## Layout

| Path | What it holds |
|-|-|
| `lib/api/` | The items, the HTTP client and the server-sent events parser |
| `lib/feed/` | The feed's state: resync, live events, paging, and late responses |
| `lib/theme/` | The theme from the tokens (`passel_tokens.g.dart` is generated: don't edit it), and spring motion |
| `lib/ui/` | The feed screen, item cards and the send sheet |
| `test/support/` | A fake of the API that follows the contract, driven step by step by the tests |
| `assets/fonts/` | Roboto Flex, under the SIL Open Font License |
| `docs/screenshots/` | The feed in the brand palette and in the wallpaper's colours, light and dark |
