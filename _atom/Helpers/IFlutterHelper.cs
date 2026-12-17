namespace Atom.Helpers;

/// <summary>
///     Finds the pinned Flutter: the one on the PATH when it is exactly the pinned version, otherwise the one
///     <c>SetupDevEnvironment</c> cloned into the tools directory. Shared by the setup target, which installs it, and
///     the mobile app's targets, which only run it.
/// </summary>
internal interface IFlutterHelper : IDevToolsHelper
{
    [ParamDefinition("flutter-version", "The Flutter version the repository pins")]
    string FlutterVersion => GetParam(() => FlutterVersion, "3.50.1");

    /// <summary>Where <c>SetupDevEnvironment</c> clones Flutter when the one on the PATH isn't the pinned one.</summary>
    string FlutterDirectory => Path.Combine(ToolsDirectory, "flutter");

    static string FlutterCommandIn(string flutterDirectory) =>
        Path.Combine(flutterDirectory,
            "bin",
            IsWindows
                ? "flutter.bat"
                : "flutter");

    /// <summary>
    ///     The pinned Flutter, from the PATH or the tools directory, without installing anything. Fails, saying to run
    ///     <c>SetupDevEnvironment</c>, when neither has it.
    /// </summary>
    async Task<FlutterTool> RequirePinnedFlutter(CancellationToken cancellationToken)
    {
        if (FindOnPath("flutter") is { } pathFlutter &&
            await ProbeFlutter(pathFlutter, cancellationToken) is { } onPath &&
            onPath.Version == FlutterVersion)
            return onPath with { Source = "PATH" };

        var command = FlutterCommandIn(FlutterDirectory);

        if (File.Exists(command) &&
            await ProbeFlutter(command, cancellationToken) is { } installed &&
            installed.Version == FlutterVersion)
            return installed with { Source = FlutterDirectory };

        throw new StepFailedException(
            $"Flutter {FlutterVersion} isn't on the PATH or in {FlutterDirectory}: " +
            "run `dotnet atom SetupDevEnvironment` first");
    }

    /// <summary>The Flutter that <paramref name="command" /> runs, or null if it doesn't run.</summary>
    async Task<FlutterTool?> ProbeFlutter(string command, CancellationToken cancellationToken)
    {
        var output = await TryGetOutput(command, ["--version", "--machine"], cancellationToken: cancellationToken);

        // A first run can print a banner before the JSON
        var start = output?.IndexOf('{') ?? -1;
        var end = output?.LastIndexOf('}') ?? -1;

        if (start < 0 || end < start)
            return null;

        try
        {
            using var json = JsonDocument.Parse(output![start..(end + 1)]);

            var version = json.RootElement.GetProperty("frameworkVersion").GetString();

            var dart = json.RootElement.TryGetProperty("dartSdkVersion", out var d)
                ? d.GetString()
                : null;

            return version is null
                ? null
                : new FlutterTool(command, version, dart, "");
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>A Flutter SDK: its <c>flutter</c> command, versions, and where it came from.</summary>
    sealed record FlutterTool(string Command, string Version, string? DartVersion, string Source)
    {
        /// <summary>The <c>dart</c> command bundled with this Flutter.</summary>
        public string DartCommand =>
            Path.Combine(Path.GetDirectoryName(Command)!,
                IsWindows
                    ? "dart.bat"
                    : "dart");
    }
}
