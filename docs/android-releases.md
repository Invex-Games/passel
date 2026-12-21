# Android releases

Passel for Android ships on the Play Store and, signed with the same release key, as an APK on each [GitHub Release](https://github.com/Invex-Games/passel/releases) ([0008](decisions/0008-android-distribution.md)). This page covers the GitHub half: installing from it, and how a release is cut.

The app signs in with Google ([0005](decisions/0005-sign-in-providers.md), [Signing in](../apps/mobile/README.md#signing-in)). The release build passes it the Google web client's id from the `GOOGLE_WEB_CLIENT_ID` repository variable (`--google-web-client-id`). An APK built without it opens on a "Not set up" page, and never falls back to the development sign-in, which `passel.link` refuses ([0016](decisions/0016-milestone-3-deploy.md)).

## Installing

### With Obtainium

[Obtainium](https://obtainium.imranr.dev/) installs apps from their GitHub Releases and keeps them up to date.

1. In Obtainium, tap **Add app** and enter `https://github.com/Invex-Games/passel`.
2. Turn on **Include prereleases**. Every release so far is a release candidate (`0.1.0-rc.N`), which GitHub marks as a pre-release, so without it Obtainium finds nothing.
3. Tap **Add**, then **Install**. Android asks once to allow installs from Obtainium.

Obtainium then checks for new releases and offers each update.

### By hand

Download `passel-<version>.apk` from the newest [release](https://github.com/Invex-Games/passel/releases) on the phone, open it, and allow the browser to install apps when Android asks. Repeat with a newer release to update.

### Checking the signature

Every release's notes give the APK's SHA-256 and its signing certificate's SHA-256 and SHA-1. The certificate is always the release key's:

| | |
|-|-|
| SHA-256 | `87:7A:59:6D:82:08:91:73:D7:CA:19:48:CB:6A:6F:24:BB:FD:2E:26:C3:FE:4C:60:BC:EA:CD:38:05:B8:0B:4A` |
| SHA-1 | `B2:FC:E7:8E:E2:D5:7C:81:ED:00:70:2A:93:6F:C7:E1:B3:85:D4:58` |

Android installs an update only when it is signed with the same key as the installed app, so an APK signed by anyone else can't replace Passel. To check a download before installing it, run `apksigner verify --print-certs passel-<version>.apk` from the Android SDK's build tools, or use an app such as AppVerifier.

## How a release is cut

There is nothing to tag or upload by hand. Every push to `main` (a merged pull request) runs the Build workflow, whose `PublishApk` job:

1. waits, like `Deploy`, for the owner's approval in the `production` environment, which holds the keystore's secrets. Both jobs start after `PublishImages`, so both deployments can be approved in one review;
2. builds the release APK with the version `PublishImages` gave the images, so the APK and the server it talks to share a version. It calls `https://passel.link` (`--android-api-url` changes it), where a debug build calls the emulator's host, signs in with the Google web client id from the `GOOGLE_WEB_CLIENT_ID` repository variable, and gets push from the four `FIREBASE_*` repository variables ([Push and devices](../apps/mobile/README.md#push-and-devices));
3. checks it with `apksigner verify`, and fails unless it is signed by the release key above. The job's log prints the certificate's SHA-1 and SHA-256, to check against the Android OAuth client;
4. creates the release `v<version>` on the commit, as a pre-release when the version has a pre-release label, with `passel-<version>.apk` attached.

A run waiting for this approval holds the Build queue as a waiting `Deploy` does ([Deploying Passel](deploying.md#deploying)): approve or reject each. Rejecting `PublishApk` while approving `Deploy` deploys the server without a release.

Re-running the job rebuilds the APK and replaces the one on that release, with its checksum in the notes; a draft that an interrupted run left behind is published. A tag is never moved: if `v<version>` exists on another commit, the job fails.

### Version names and codes

The version name is the release's version, such as `0.1.0-rc.98`. The version code comes from the version alone, so it rises with every release on `main` and a final release sorts above its release candidates:

```
major × 100,000,000 + minor × 1,000,000 + patch × 10,000 + (N for -rc.N, or 9,999 for a final release)
```

So `0.1.0-rc.98` is `1,000,098`, and `0.1.0` would be `1,009,999`. The scheme holds while the major version is at most 20, minor and patch at most 99, and N below 9,999; outside that the build fails rather than publish a code that could go backwards. Play rejects an upload whose code isn't higher than the last one, so the scheme must not change once Play has a release.

## Building a signed APK locally

CI is where releases are built. A local build on the owner's machine is the fallback; it needs a JDK (17 or later) and the Android SDK, as `BuildMobile` does.

The keystore and its password come from .NET user secrets on the `_atom` project, never from a file in the repository. Set them once from the password manager's copy, in the repository's root:

```powershell
dotnet user-secrets set android-keystore-base64 ([Convert]::ToBase64String([IO.File]::ReadAllBytes("<path to the keystore>"))) --project _atom
dotnet user-secrets set android-keystore-password "<the keystore's password>" --project _atom
```

Then build it, with the release key's alias and the version, since GitVersion can't read a worktree:

```
dotnet atom BuildMobileRelease --android-key-alias passel-release --google-web-client-id <the web client id> --firebase-android-app-id <app id> --firebase-android-api-key <API key> --firebase-project-number <project number> --firebase-project-id <project id> --image-version <version>
```

The web client id and the four Firebase values are in [0014](decisions/0014-owner-only-steps.md); without the client id the APK can't sign in, and without the Firebase values it gets no pushes. It writes `apps/mobile/build/app/outputs/flutter-apk/passel-<version>.apk`, verified as CI's is. The keystore is decoded to a temporary file outside the repository for the build and deleted after it.
