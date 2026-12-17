# The end-to-end check

Milestone 2 is done when `aspire run` starts everything, and a note sent from any of the web app, the extension (loaded unpacked) and the app on the emulator appears live on the other two. This page records that check, run on 18 December 2026.

## How it was run

1. `dotnet aspire run` from the repository's root started PostgreSQL, the API on port 5080, the web app on port 5173 and the extension's `wxt dev`.
2. Playwright's Chromium opened with `apps/extension/.output/chrome-mv3-dev` loaded unpacked, with one tab on the web app and one on the extension's popup page.
3. `flutter run` started the app on an Android emulator (API 36), with its default API address, `http://10.0.2.2:5080`.
4. All three clients showed **Live**, with an empty feed.
5. One note was sent from each client in turn. After each, the other two were captured as they were: no reload, no restart and no pull to refresh. So each note reached them through the live event stream.

## 1. From the web app

The note sent from the web app, and the same note on the extension and the app.

| Web app (sent) | Extension | Android app |
|-|-|-|
| ![The web app after sending](screenshots/milestone-2/end-to-end/1-web-sent.png) | ![The extension's popup](screenshots/milestone-2/end-to-end/1-extension-received.png) | ![The Android app](screenshots/milestone-2/end-to-end/1-app-received.png) |

## 2. From the extension

| Extension (sent) | Web app | Android app |
|-|-|-|
| ![The extension after sending](screenshots/milestone-2/end-to-end/2-extension-sent.png) | ![The web app](screenshots/milestone-2/end-to-end/2-web-received.png) | ![The Android app](screenshots/milestone-2/end-to-end/2-app-received.png) |

## 3. From the Android app

| Android app (writing) | Android app (sent) | Web app | Extension |
|-|-|-|-|
| ![The send sheet](screenshots/milestone-2/end-to-end/3-app-compose.png) | ![The app after sending](screenshots/milestone-2/end-to-end/3-app-sent.png) | ![The web app](screenshots/milestone-2/end-to-end/3-web-received.png) | ![The extension's popup](screenshots/milestone-2/end-to-end/3-extension-received.png) |
