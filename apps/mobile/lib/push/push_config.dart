/// The Firebase options, build values that are the repository variables of decision 0014:
///
/// ```
/// --dart-define=PASSEL_FIREBASE_APP_ID=<FIREBASE_ANDROID_APP_ID>
/// --dart-define=PASSEL_FIREBASE_API_KEY=<FIREBASE_ANDROID_API_KEY>
/// --dart-define=PASSEL_FIREBASE_SENDER_ID=<FIREBASE_PROJECT_NUMBER>
/// --dart-define=PASSEL_FIREBASE_PROJECT_ID=<FIREBASE_PROJECT_ID>
/// ```
///
/// The Android build writes them as the string resources Firebase starts from
/// (android/app/build.gradle.kts), and fails when only some are set. The app reads only whether they
/// are: with none, push is off.
const _firebaseAppId = String.fromEnvironment('PASSEL_FIREBASE_APP_ID');
const _firebaseApiKey = String.fromEnvironment('PASSEL_FIREBASE_API_KEY');
const _firebaseSenderId = String.fromEnvironment('PASSEL_FIREBASE_SENDER_ID');
const _firebaseProjectId = String.fromEnvironment('PASSEL_FIREBASE_PROJECT_ID');

/// Whether the build has the Firebase options, so the app registers for push.
const pushConfigured =
    _firebaseAppId != '' &&
    _firebaseApiKey != '' &&
    _firebaseSenderId != '' &&
    _firebaseProjectId != '';
