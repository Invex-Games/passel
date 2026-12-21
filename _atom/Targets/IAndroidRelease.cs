using System.Text.RegularExpressions;

namespace Atom.Targets;

/// <summary>
///     Builds the Flutter app's release APK, signed with the release key, and on <c>main</c> publishes it on a GitHub
///     Release (0008). The keystore reaches the build as a secret: in CI from the <c>production</c> environment, locally
///     from .NET user secrets on this project. It is written to a temporary file outside the repository for Gradle,
///     which reads it through environment variables (<c>apps/mobile/android/app/build.gradle.kts</c>), and deleted
///     after the build.
/// </summary>
/// <remarks>
///     <para>
///         Every APK is checked with <c>apksigner verify</c>, and its signing certificate must be the release key's,
///         whose SHA-1 is recorded in 0014: a wrong keystore fails the build instead of publishing an APK that can't
///         update the installed app.
///     </para>
///     <para>
///         The version name is the release's version, and the version code is derived from it alone
///         (<see cref="VersionCodeFor" />), so a rebuild of a release gets the same code.
///     </para>
/// </remarks>
internal interface IAndroidRelease : IMobileApp, IImages
{
    /// <summary>The release key's SHA-1, from 0014. It is public, as the Android OAuth client is registered with it.</summary>
    private const string RecordedReleaseKeySha1 = "B2:FC:E7:8E:E2:D5:7C:81:ED:00:70:2A:93:6F:C7:E1:B3:85:D4:58";

    private const string KeystoreVariable = "PASSEL_ANDROID_KEYSTORE";
    private const string KeystorePasswordVariable = "PASSEL_ANDROID_KEYSTORE_PASSWORD";
    private const string KeyAliasVariable = "PASSEL_ANDROID_KEY_ALIAS";

    [SecretDefinition("android-keystore-base64", "The Android release keystore, base64-encoded")]
    string? AndroidKeystoreBase64 => GetParam(() => AndroidKeystoreBase64);

    [SecretDefinition("android-keystore-password", "The release keystore's password, which is also the key's")]
    string? AndroidKeystorePassword => GetParam(() => AndroidKeystorePassword);

    [ParamDefinition("android-key-alias", "The release key's alias in the keystore")]
    string? AndroidKeyAlias => GetParam(() => AndroidKeyAlias);

    [ParamDefinition("android-release-key-sha1",
        "The SHA-1 the release APK's signing certificate must have; the release key's (0014) when unset")]
    string AndroidReleaseKeySha1 => GetParam(() => AndroidReleaseKeySha1, RecordedReleaseKeySha1);

    [ParamDefinition("android-api-url", "The API's origin that the release APK calls")]
    string AndroidApiUrl => GetParam(() => AndroidApiUrl, "https://passel.link");

    [ParamDefinition("google-web-client-id",
        "The Google web client's id (0014), which the release APK signs in with; without it the APK shows Not set up")]
    string? GoogleWebClientId => GetParam(() => GoogleWebClientId);

    [ParamDefinition("publish-apk", "Whether PublishApk creates the GitHub Release; in CI only on a push to main")]
    bool PublishApkRelease => GetParam(() => PublishApkRelease, false, value => bool.TryParse(value, out var publish) && publish);

    Target BuildMobileRelease =>
        t => t
            .DescribedAs("Builds the Flutter app's release APK, signed with the release key, and verifies its signature")
            .RequiresParam(nameof(AndroidKeystoreBase64))
            .RequiresParam(nameof(AndroidKeystorePassword))
            .RequiresParam(nameof(AndroidKeyAlias))
            .UsesParam(nameof(AndroidReleaseKeySha1))
            .UsesParam(nameof(AndroidApiUrl))
            .UsesParam(nameof(GoogleWebClientId))
            .UsesParam(nameof(FirebaseAndroidAppId))
            .UsesParam(nameof(FirebaseAndroidApiKey))
            .UsesParam(nameof(FirebaseProjectNumber))
            .UsesParam(nameof(FirebaseProjectId))
            .UsesParam(nameof(ImageTag))
            .Executes(async cancellationToken =>
            {
                if (await RequireMobileFlutter(cancellationToken) is not { } flutter)
                    return;

                await BuildSignedApk(flutter, await ResolveImageVersion(cancellationToken), cancellationToken);
            });

    Target PublishApk =>
        t => t
            .DescribedAs(
                "Builds the signed release APK of the published release and, with publish-apk, attaches it to a GitHub Release")
            .ConsumesVariable(nameof(PublishImages), nameof(ReleaseVersion))
            .RequiresParam(nameof(AndroidKeystoreBase64))
            .RequiresParam(nameof(AndroidKeystorePassword))
            .RequiresParam(nameof(AndroidKeyAlias))
            .UsesParam(nameof(AndroidReleaseKeySha1))
            .UsesParam(nameof(AndroidApiUrl))
            .UsesParam(nameof(GoogleWebClientId))
            .UsesParam(nameof(FirebaseAndroidAppId))
            .UsesParam(nameof(FirebaseAndroidApiKey))
            .UsesParam(nameof(FirebaseProjectNumber))
            .UsesParam(nameof(FirebaseProjectId))
            .UsesParam(nameof(PublishApkRelease))
            .UsesParam(nameof(GithubToken))
            .Executes(async cancellationToken =>
            {
                // A manual run of the Build workflow on another branch must not publish what main never had
                if (PublishApkRelease && Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true" &&
                    Environment.GetEnvironmentVariable("GITHUB_REF") != "refs/heads/main")
                    throw new StepFailedException(
                        $"APKs are published from main only, not {Environment.GetEnvironmentVariable("GITHUB_REF")}");

                var version = ReleaseVersion ?? "";

                if (!VersionPattern.IsMatch(version))
                    throw new StepFailedException($"PublishImages handed on no valid release version: '{version}'");

                // PASSEL_SETUP_MOBILE=0 would skip the build; a release job without its APK must fail, not pass
                var flutter = await RequireMobileFlutter(cancellationToken) ??
                              throw new StepFailedException("PublishApk needs the mobile app; unset PASSEL_SETUP_MOBILE");

                var apk = await BuildSignedApk(flutter, version, cancellationToken);

                if (!PublishApkRelease)
                {
                    Logger.LogInformation("Built {Apk}; not published (publish-apk is off)", apk.Path);

                    return;
                }

                await PublishToGitHubRelease(version, apk, cancellationToken);
            });

    /// <summary>
    ///     The version code for a version: <c>major × 10⁸ + minor × 10⁶ + patch × 10⁴</c>, plus the pre-release number
    ///     (main's <c>rc.N</c>, below 9,999) or 9,999 for a release without one. So it rises with every build on
    ///     <c>main</c>, a release sorts above its release candidates, and it stays below Play's limit of 2,100,000,000
    ///     up to major version 20.
    /// </summary>
    static int VersionCodeFor(string version)
    {
        var match = VersionCodePattern.Match(version);

        if (!match.Success)
            throw new StepFailedException(
                $"{version} has no version code: a pre-release must end in a number, as main's rc.N does");

        var major = int.Parse(match.Groups["major"].Value);
        var minor = int.Parse(match.Groups["minor"].Value);
        var patch = int.Parse(match.Groups["patch"].Value);

        var build = match.Groups["pre"].Success
            ? int.Parse(match.Groups["number"].Value)
            : 9_999;

        if (major > 20 || minor > 99 || patch > 99 || build is < 0 or > 9_999 ||
            (match.Groups["pre"].Success && build == 9_999))
            throw new StepFailedException($"{version} is outside the version code scheme in IAndroidRelease");

        return major * 100_000_000 + minor * 1_000_000 + patch * 10_000 + build;
    }

    private static readonly Regex VersionCodePattern = new(
        @"^(?<major>[0-9]{1,2})\.(?<minor>[0-9]{1,3})\.(?<patch>[0-9]{1,3})(?<pre>-(?:[0-9A-Za-z-]+\.)*(?<number>[0-9]{1,5}))?$",
        RegexOptions.CultureInvariant);

    /// <summary>
    ///     Builds the release APK for <paramref name="version" />, signed with the release key, verifies its signature
    ///     and certificate, and copies it to <c>passel-&lt;version&gt;.apk</c> beside Flutter's output.
    /// </summary>
    private async Task<SignedApk> BuildSignedApk(FlutterTool flutter, string version, CancellationToken cancellationToken)
    {
        var versionCode = VersionCodeFor(version);

        Logger.LogInformation("Building the release APK {Version} (version code {Code}) with Flutter {Flutter} from {Source}",
            version,
            versionCode,
            flutter.Version,
            flutter.Source);

        if (string.IsNullOrWhiteSpace(GoogleWebClientId))
            Logger.LogWarning("No google-web-client-id: the APK can't sign in, and opens on Not set up");

        // Before the keystore is written, so a partial set fails with nothing to clean up
        var firebase = FirebaseDefines();
        var keystore = WriteKeystore();

        try
        {
            await Run(flutter.Command,
                [
                    "build", "apk", "--release", "--no-pub",
                    $"--build-name={version}",
                    $"--build-number={versionCode}",
                    // The debug build's default is the emulator's host
                    $"--dart-define=PASSEL_API_URL={AndroidApiUrl}",
                    // Google sign-in; without it the app opens on Not set up and never falls back to the Dev scheme
                    ..(string.IsNullOrWhiteSpace(GoogleWebClientId)
                        ? Array.Empty<string>()
                        : [$"--dart-define=PASSEL_GOOGLE_SERVER_CLIENT_ID={GoogleWebClientId.Trim()}"]),
                    // Push; without the Firebase options the app runs with push off
                    ..firebase,
                ],
                MobileAppDirectory,
                new()
                {
                    [KeystoreVariable] = keystore,
                    [KeystorePasswordVariable] = AndroidKeystorePassword,
                    [KeyAliasVariable] = AndroidKeyAlias,
                },
                cancellationToken);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            throw new StepFailedException(
                "flutter build apk --release failed. It needs a JDK (17 or later) and the Android SDK (ANDROID_HOME), " +
                "and the keystore, its password and the key's alias must match",
                ex);
        }
        finally
        {
            File.Delete(keystore);
        }

        var outputs = Path.Join(MobileAppDirectory, "build", "app", "outputs", "flutter-apk");
        var apk = Path.Join(outputs, $"passel-{version}.apk");
        File.Copy(Path.Join(outputs, "app-release.apk"), apk, true);

        var certificate = await VerifySignature(apk, cancellationToken);

        Logger.LogInformation("Built {Apk}, SHA-256 {Sha256}", apk, Sha256Of(apk));

        return new(apk, certificate);
    }

    /// <summary>
    ///     Decodes the keystore into a new temporary file, readable only by this user, outside the repository; the caller
    ///     deletes it.
    /// </summary>
    private string WriteKeystore()
    {
        byte[] bytes;

        try
        {
            bytes = Convert.FromBase64String(string.Concat((AndroidKeystoreBase64 ?? "").Where(c => !char.IsWhiteSpace(c))));
        }
        catch (FormatException)
        {
            throw new StepFailedException("android-keystore-base64 is not base64");
        }

        // A build that was killed rather than cancelled skipped its finally: remove what it left. Only keystores a day
        // old, since a build in another checkout may be using a newer one, and a build takes minutes
        foreach (var stale in Directory.EnumerateFiles(Path.GetTempPath(), "passel-release-*.keystore")
                     .Where(file => File.GetLastWriteTimeUtc(file) < DateTime.UtcNow.AddDays(-1)))
            try
            {
                File.Delete(stale);
            }
            catch (IOException)
            {
                // Another build still has it open; that build deletes it
            }

        var path = Path.Join(Path.GetTempPath(), $"passel-release-{Guid.NewGuid():N}.keystore");

        var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };

        if (!OperatingSystem.IsWindows())
            options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;

        using (var file = new FileStream(path, options))
            file.Write(bytes);

        return path;
    }

    /// <summary>
    ///     Runs <c>apksigner verify</c> from the newest build tools in the Android SDK, logs the signing certificate's
    ///     digests, and fails unless the APK has one signer whose SHA-1 is <see cref="AndroidReleaseKeySha1" />.
    /// </summary>
    private async Task<Certificate> VerifySignature(string apk, CancellationToken cancellationToken)
    {
        var apksigner = FindApksigner();

        var output = await TryGetOutput(apksigner, ["verify", "--verbose", "--print-certs", apk], null, cancellationToken) ??
                     throw new StepFailedException($"apksigner verify rejected {apk}: it is not validly signed");

        foreach (var line in output.Split('\n').Select(line => line.Trim()).Where(line => line.StartsWith("Verified using", StringComparison.Ordinal)))
            Logger.LogInformation("apksigner: {Line}", line);

        // The output holds only public certificate data, and is what's needed to fix the parsing when apksigner changes
        IReadOnlyList<ApksignerCertificate> signers;

        try
        {
            signers = ApksignerOutput.Signers(output);
        }
        catch (FormatException ex)
        {
            throw new StepFailedException($"{ex.Message} in {apk}. apksigner printed:\n{output}");
        }

        if (signers.Count != 1)
            throw new StepFailedException(
                $"apksigner found {signers.Count} signers in {apk}; a release APK has one. apksigner printed:\n{output}");

        var certificate = new Certificate(Colons(signers[0].Sha1), Colons(signers[0].Sha256));

        // The line to check against the Android OAuth client and Play's app signing page
        Logger.LogInformation("Release signing certificate SHA-1: {Sha1}", certificate.Sha1);
        Logger.LogInformation("Release signing certificate SHA-256: {Sha256}", certificate.Sha256);

        if (!string.Equals(certificate.Sha1, Colons(AndroidReleaseKeySha1), StringComparison.Ordinal))
            throw new StepFailedException(
                $"{apk} is signed by {certificate.Sha1}, not the release key {Colons(AndroidReleaseKeySha1)}: " +
                "check the keystore and the key's alias");

        return certificate;
    }

    private static string Colons(string digest)
    {
        var hex = string.Concat(digest.Where(char.IsAsciiHexDigit)).ToUpperInvariant();

        return string.Join(':', Enumerable.Range(0, hex.Length / 2).Select(i => hex.Substring(i * 2, 2)));
    }

    /// <summary>apksigner from the newest build tools in <c>ANDROID_HOME</c> (or <c>ANDROID_SDK_ROOT</c>).</summary>
    private static string FindApksigner()
    {
        var sdk = Environment.GetEnvironmentVariable("ANDROID_HOME") is { Length: > 0 } home
            ? home
            : Environment.GetEnvironmentVariable("ANDROID_SDK_ROOT");

        var buildTools = sdk is null ? null : Path.Join(sdk, "build-tools");

        var newest = buildTools is not null && Directory.Exists(buildTools)
            ? Directory.GetDirectories(buildTools)
                .Select(directory => (directory, version: Version.TryParse(Path.GetFileName(directory), out var v) ? v : null))
                .Where(tools => tools.version is not null)
                .OrderByDescending(tools => tools.version)
                .Select(tools => Path.Join(tools.directory, IsWindows ? "apksigner.bat" : "apksigner"))
                .FirstOrDefault(File.Exists)
            : null;

        return newest ?? throw new StepFailedException(
            "apksigner wasn't found: the Android SDK's build tools must be in ANDROID_HOME");
    }

    /// <summary>
    ///     Attaches the APK to the GitHub Release <c>v&lt;version&gt;</c>, creating the release, and its tag on this
    ///     commit, if they don't exist. A pre-release version makes a pre-release. A tag is never moved: if it exists,
    ///     it must be on this commit (a re-run). An existing release, or a draft an interrupted run left, gets the new
    ///     APK, notes with its checksum, and is published.
    /// </summary>
    /// <remarks>
    ///     GitVersion reads <c>v</c> tags, but a tag with the version GitVersion gave its own commit changes no later
    ///     version.
    /// </remarks>
    private async Task PublishToGitHubRelease(string version, SignedApk apk, CancellationToken cancellationToken)
    {
        if (string.IsNullOrEmpty(GithubToken))
            throw new StepFailedException("Publishing the APK needs github-token");

        var repository = Environment.GetEnvironmentVariable("GITHUB_REPOSITORY") is { Length: > 0 } name
            ? name
            : "Invex-Games/passel";

        var tag = $"v{version}";
        var revision = await Git(["rev-parse", "HEAD"], cancellationToken);

        // gh takes the token from the environment, never from a command line
        var gh = new Dictionary<string, string?>
        {
            ["GH_TOKEN"] = GithubToken,
            ["GH_REPO"] = repository,
            ["GH_PROMPT_DISABLED"] = "1",
        };

        var tagged = await TaggedCommit(repository, tag, gh, cancellationToken);

        if (tagged is not null && tagged != revision)
            throw new StepFailedException($"{tag} is already on commit {tagged}, not {revision}; a tag is never moved");

        // gh release view finds a draft too, such as one an interrupted gh release create left behind
        var release = await TryGetOutput("gh", ["release", "view", tag, "--json", "tagName", "--jq", ".tagName"], gh, cancellationToken);

        var notes = Path.Join(Path.GetTempPath(), $"passel-release-notes-{Guid.NewGuid():N}.md");

        await File.WriteAllTextAsync(notes,
            $"""
             Passel {version} for Android, built from {revision}.

             Install it from this release with Obtainium, or download `{Path.GetFileName(apk.Path)}` and open it on the phone: https://github.com/{repository}/blob/main/docs/android-releases.md

             | | |
             |-|-|
             | APK SHA-256 | `{Sha256Of(apk.Path)}` |
             | Signing certificate SHA-256 | `{apk.Certificate.Sha256}` |
             | Signing certificate SHA-1 | `{apk.Certificate.Sha1}` |
             """,
            cancellationToken);

        try
        {
            if (release == tag)
            {
                // A re-run, or a draft that gh release create left when it stopped after creating it: replace the APK,
                // then publish the release on this commit with notes that describe the APK it now has
                Logger.LogInformation("The release {Tag} exists; replacing its APK", tag);
                await Run("gh", ["release", "upload", tag, apk.Path, "--clobber"], environment: gh, cancellationToken: cancellationToken);

                await Run("gh",
                    [
                        "release", "edit", tag,
                        "--target", revision,
                        "--title", $"Passel {version}",
                        "--notes-file", notes,
                        $"--prerelease={(version.Contains('-') ? "true" : "false")}",
                        "--draft=false",
                    ],
                    environment: gh,
                    cancellationToken: cancellationToken);
            }
            else
            {
                await Run("gh",
                    [
                        "release", "create", tag, apk.Path,
                        tagged is null ? "--target" : "--verify-tag",
                        tagged is null ? revision : "",
                        "--title", $"Passel {version}",
                        "--notes-file", notes,
                        version.Contains('-') ? "--prerelease" : "",
                    ],
                    environment: gh,
                    cancellationToken: cancellationToken);
            }
        }
        finally
        {
            File.Delete(notes);
        }

        Logger.LogInformation("Published {Apk} on the release {Tag}", Path.GetFileName(apk.Path), tag);
    }

    /// <summary>
    ///     The commit <paramref name="tag" /> points at in the repository, or null if there is no such tag. Fails when
    ///     GitHub can't be asked, so that a tag is never created over one it couldn't see.
    /// </summary>
    private async Task<string?> TaggedCommit(
        string repository,
        string tag,
        Dictionary<string, string?> gh,
        CancellationToken cancellationToken)
    {
        // matching-refs answers an empty list, not 404, when there is no such tag; it matches prefixes, so select exactly
        var reference = await TryGetOutput("gh",
                            [
                                "api", $"repos/{repository}/git/matching-refs/tags/{tag}",
                                "--jq", $".[] | select(.ref == \"refs/tags/{tag}\") | .object.type + \" \" + .object.sha",
                            ],
                            gh,
                            cancellationToken) ??
                        throw new StepFailedException($"Could not ask GitHub whether {tag} exists");

        if (reference.Length == 0)
            return null;

        var parts = reference.Split(' ', 2);

        // An annotated tag points at a tag object, which points at the commit
        return parts[0] == "tag"
            ? await TryGetOutput("gh", ["api", $"repos/{repository}/git/tags/{parts[1]}", "--jq", ".object.sha"], gh, cancellationToken) ??
              throw new StepFailedException($"Could not read the annotated tag {tag}")
            : parts[1];
    }

    /// <summary>A signed APK and its signing certificate's digests, in the colon form 0014 records.</summary>
    private sealed record SignedApk(string Path, Certificate Certificate);

    private sealed record Certificate(string Sha1, string Sha256);
}
