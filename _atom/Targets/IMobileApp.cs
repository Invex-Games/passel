namespace Atom.Targets;

/// <summary>
///     Tests and builds the Flutter app in <c>apps/mobile</c> with the pinned Flutter. Neither installs anything:
///     <c>SetupDevEnvironment</c> installs Flutter and runs <c>flutter pub get</c>. With <c>PASSEL_SETUP_MOBILE=0</c>
///     both skip, as the setup does.
/// </summary>
internal interface IMobileApp : IFlutterHelper
{
    string MobileAppDirectory => Path.Combine(RepositoryRoot, "apps", "mobile");

    // The Firebase options (0014): public values, kept as repository variables, which the app gets as build values
    // and its Gradle build writes as Android string resources (apps/mobile/android/app/build.gradle.kts)

    [ParamDefinition("firebase-android-app-id", "The Firebase Android app's id (0014); push is off without the four Firebase values")]
    string? FirebaseAndroidAppId => GetParam(() => FirebaseAndroidAppId);

    [ParamDefinition("firebase-android-api-key", "The Firebase Android app's API key (0014), a public value")]
    string? FirebaseAndroidApiKey => GetParam(() => FirebaseAndroidApiKey);

    [ParamDefinition("firebase-project-number", "The Firebase project's number (0014), FCM's sender id")]
    string? FirebaseProjectNumber => GetParam(() => FirebaseProjectNumber);

    [ParamDefinition("firebase-project-id", "The Firebase project's id (0014)")]
    string? FirebaseProjectId => GetParam(() => FirebaseProjectId);

    /// <summary>
    ///     The <c>--dart-define</c> arguments for the Firebase options: all four, or none, which builds the app with push
    ///     off. Some but not all of them fails, since the app would start Firebase with options that can't work.
    /// </summary>
    string[] FirebaseDefines()
    {
        (string Define, string Param, string? Value)[] options =
        [
            ("PASSEL_FIREBASE_APP_ID", "firebase-android-app-id", FirebaseAndroidAppId),
            ("PASSEL_FIREBASE_API_KEY", "firebase-android-api-key", FirebaseAndroidApiKey),
            ("PASSEL_FIREBASE_SENDER_ID", "firebase-project-number", FirebaseProjectNumber),
            ("PASSEL_FIREBASE_PROJECT_ID", "firebase-project-id", FirebaseProjectId),
        ];

        var missing = options.Where(option => string.IsNullOrWhiteSpace(option.Value)).Select(option => option.Param).ToList();

        if (missing.Count == options.Length)
        {
            Logger.LogInformation("No Firebase options: the APK is built with push off");

            return [];
        }

        if (missing.Count > 0)
            throw new StepFailedException(
                $"Push needs all four Firebase values; not set: {string.Join(", ", missing)}");

        Logger.LogInformation("Push is on: Firebase project {Project}", FirebaseProjectId!.Trim());

        return options.Select(option => $"--dart-define={option.Define}={option.Value!.Trim()}").ToArray();
    }

    Target TestMobile =>
        t => t
            .DescribedAs("Checks the Flutter app's formatting, analyzes it and runs its unit and widget tests")
            .Executes(async cancellationToken =>
            {
                if (await RequireMobileFlutter(cancellationToken) is not { } flutter)
                    return;

                await Run(flutter.DartCommand,
                    ["format", "--output=none", "--set-exit-if-changed", "lib", "test", "tool"],
                    MobileAppDirectory,
                    cancellationToken: cancellationToken);

                await Run(flutter.Command, ["analyze", "--no-pub"], MobileAppDirectory, cancellationToken: cancellationToken);
                await Run(flutter.Command, ["test", "--no-pub"], MobileAppDirectory, cancellationToken: cancellationToken);
            });

    Target BuildMobile =>
        t => t
            .DescribedAs("Builds the Flutter app's debug APK; needs a JDK and the Android SDK")
            .UsesParam(nameof(FirebaseAndroidAppId))
            .UsesParam(nameof(FirebaseAndroidApiKey))
            .UsesParam(nameof(FirebaseProjectNumber))
            .UsesParam(nameof(FirebaseProjectId))
            .Executes(async cancellationToken =>
            {
                if (await RequireMobileFlutter(cancellationToken) is not { } flutter)
                    return;

                var firebase = FirebaseDefines();

                try
                {
                    await Run(flutter.Command,
                        ["build", "apk", "--debug", "--no-pub", ..firebase],
                        MobileAppDirectory,
                        cancellationToken: cancellationToken);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    throw new StepFailedException(
                        "flutter build apk failed. The APK build needs a JDK (17 or later) and the Android SDK " +
                        "(ANDROID_HOME), which the bootstrap doesn't install; `flutter doctor` says what is missing",
                        ex);
                }

                Logger.LogInformation("Built {Apk}",
                    Path.Combine(MobileAppDirectory, "build", "app", "outputs", "flutter-apk", "app-debug.apk"));
            });

    /// <summary>
    ///     The pinned Flutter, once the app's packages are restored; null, after saying so, when
    ///     <c>PASSEL_SETUP_MOBILE=0</c> turns the mobile app off.
    /// </summary>
    async Task<FlutterTool?> RequireMobileFlutter(CancellationToken cancellationToken)
    {
        if (!SetupMobile)
        {
            Logger.LogInformation("{Variable}=0: skipping the mobile app", SetupMobileVariable);

            return null;
        }

        var flutter = await RequirePinnedFlutter(cancellationToken);

        if (!File.Exists(Path.Combine(MobileAppDirectory, ".dart_tool", "package_config.json")))
            throw new StepFailedException(
                "The mobile app's packages aren't restored: run `dotnet atom SetupDevEnvironment` first");

        Logger.LogInformation("Flutter {Version} from {Source}", flutter.Version, flutter.Source);

        return flutter;
    }
}
