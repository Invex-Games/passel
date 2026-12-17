namespace Atom.Targets;

/// <summary>
///     Tests and builds the Flutter app in <c>apps/mobile</c> with the pinned Flutter. Neither installs anything:
///     <c>SetupDevEnvironment</c> installs Flutter and runs <c>flutter pub get</c>. With <c>PASSEL_SETUP_MOBILE=0</c>
///     both skip, as the setup does.
/// </summary>
internal interface IMobileApp : IFlutterHelper
{
    string MobileAppDirectory => Path.Combine(RepositoryRoot, "apps", "mobile");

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
            .Executes(async cancellationToken =>
            {
                if (await RequireMobileFlutter(cancellationToken) is not { } flutter)
                    return;

                try
                {
                    await Run(flutter.Command,
                        ["build", "apk", "--debug", "--no-pub"],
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
    private async Task<FlutterTool?> RequireMobileFlutter(CancellationToken cancellationToken)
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
