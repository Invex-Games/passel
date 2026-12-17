namespace Atom.Targets;

/// <summary>
///     Installs the pinned Node, npm and Flutter when the machine doesn't already have them, restores the packages,
///     and reports every tool's version. The bootstraps (<c>eng/bootstrap.sh</c> and <c>eng/bootstrap.ps1</c>) run it
///     after they have made sure the .NET SDK is there.
/// </summary>
internal interface ISetupDevEnvironment : IDevToolsHelper
{
    [ParamDefinition("flutter-version", "The Flutter version the repository pins")]
    string FlutterVersion => GetParam(() => FlutterVersion, "3.50.1");

    [ParamDefinition("npm-version", "The npm version installed into the pinned Node")]
    string NpmVersion => GetParam(() => NpmVersion, "12.2.3");

    /// <summary>The Node version, from <c>.node-version</c>, which <c>actions/setup-node</c> reads too.</summary>
    string NodeVersion => File.ReadAllText(Path.Combine(RepositoryRoot, ".node-version")).Trim().TrimStart('v');

    Target SetupDevEnvironment =>
        t => t
            .DescribedAs("Installs the pinned Node, npm and Flutter where needed, restores packages and reports versions")
            .Executes(async cancellationToken =>
            {
                Directory.CreateDirectory(ToolsDirectory);
                Logger.LogInformation("Tools directory: {ToolsDirectory}", ToolsDirectory);

                List<ToolReport> report = [];
                List<string> pathDirectories = [];

                var dotnetVersion = await TryGetOutput("dotnet", ["--version"], cancellationToken: cancellationToken);
                // dotnet itself refuses to run when no SDK satisfies global.json, so any version it reports is the right one
                report.Add(new(".NET SDK", dotnetVersion, ReadGlobalJsonSdkVersion(), "global.json") { Exact = false });

                var node = await EnsureNode(cancellationToken);
                pathDirectories.Add(node.BinDirectory);
                report.Add(new("Node", node.Version, NodeVersion, node.Source));
                report.Add(new("npm", node.NpmVersion, NpmVersion, node.Source));

                string? flutterCommand = null;

                if (SetupMobile)
                {
                    var flutter = await EnsureFlutter(cancellationToken);
                    flutterCommand = flutter.Command;
                    pathDirectories.Add(Path.GetDirectoryName(flutter.Command)!);
                    report.Add(new("Flutter", flutter.Version, FlutterVersion, flutter.Source));
                    report.Add(new("Dart", flutter.DartVersion, null, flutter.Source));
                }
                else
                {
                    Logger.LogInformation("{Variable}=0: skipping Flutter", SetupMobileVariable);
                }

                await RestorePackages(node, flutterCommand, cancellationToken);

                WritePathDirectories(pathDirectories);

                Logger.LogInformation("Tool versions:{NewLine}{Report}",
                    Environment.NewLine,
                    string.Join(Environment.NewLine, report.Select(r => r.ToString())));

                var wrong = report.Where(r => !r.IsOk).ToList();

                if (wrong.Count > 0)
                    throw new StepFailedException(
                        $"Wrong or missing versions: {string.Join(", ", wrong.Select(r => r.Tool))}");
            });

    private string ReadGlobalJsonSdkVersion()
    {
        using var json = JsonDocument.Parse(File.ReadAllText(Path.Combine(RepositoryRoot, "global.json")));

        return json.RootElement.GetProperty("sdk").GetProperty("version").GetString()!;
    }

    // ---- Node and npm ------------------------------------------------------------------------------------------

    private string NodeDirectory => Path.Combine(ToolsDirectory, "node");

    private static string NodeBinDirectoryOf(string nodeDirectory) =>
        IsWindows
            ? nodeDirectory
            : Path.Combine(nodeDirectory, "bin");

    private static string NpmIn(string binDirectory) =>
        Path.Combine(binDirectory,
            IsWindows
                ? "npm.cmd"
                : "npm");

    /// <summary>
    ///     The Node on the PATH when both it and its npm are the pinned versions; otherwise the Node in the tools
    ///     directory, installed and given the pinned npm as needed. A global Node is never changed.
    /// </summary>
    private async Task<NodeTool> EnsureNode(CancellationToken cancellationToken)
    {
        if (FindOnPath("node") is { } pathNode &&
            await ProbeNode(Path.GetDirectoryName(pathNode)!, cancellationToken) is { } onPath &&
            onPath.Version == NodeVersion &&
            onPath.NpmVersion == NpmVersion)
        {
            Logger.LogInformation("Using Node {Version} and npm {NpmVersion} from the PATH ({Path})",
                onPath.Version,
                onPath.NpmVersion,
                pathNode);

            return onPath with { Source = "PATH" };
        }

        var binDirectory = NodeBinDirectoryOf(NodeDirectory);
        var installed = await ProbeNode(binDirectory, cancellationToken);

        if (installed?.Version != NodeVersion)
        {
            await InstallNode(cancellationToken);
            installed = await ProbeNode(binDirectory, cancellationToken) ??
                        throw new StepFailedException($"Node was installed into {NodeDirectory} but doesn't run");
        }

        if (installed.NpmVersion != NpmVersion)
        {
            Logger.LogInformation("Installing npm {NpmVersion} into {NodeDirectory} (it has {Installed})",
                NpmVersion,
                NodeDirectory,
                installed.NpmVersion ?? "none");

            await Run(NpmIn(binDirectory),
                ["install", "--global", $"npm@{NpmVersion}", "--prefix", NodeDirectory, "--no-fund", "--no-audit"],
                environment: PathWith(binDirectory),
                cancellationToken: cancellationToken);

            installed = await ProbeNode(binDirectory, cancellationToken) ??
                        throw new StepFailedException("Node stopped running after npm was installed");
        }

        return installed with { Source = NodeDirectory };
    }

    private async Task<NodeTool?> ProbeNode(string binDirectory, CancellationToken cancellationToken)
    {
        var nodeCommand = Path.Combine(binDirectory,
            IsWindows
                ? "node.exe"
                : "node");

        if (!File.Exists(nodeCommand))
            return null;

        var version = (await TryGetOutput(nodeCommand, ["--version"], cancellationToken: cancellationToken))
            ?.TrimStart('v');

        if (version is null)
            return null;

        var npm = NpmIn(binDirectory);

        // The npm installed into this Node, read from its package.json. Asking npm.cmd isn't reliable on Windows:
        // it hands over to an npm in the user's global prefix when there is one, and whether it finds that prefix
        // differs between Windows PowerShell and PowerShell 7.
        var npmPackage = IsWindows
            ? Path.Combine(binDirectory, "node_modules", "npm", "package.json")
            : Path.Combine(binDirectory, "..", "lib", "node_modules", "npm", "package.json");

        string? npmVersion = null;

        if (File.Exists(npmPackage))
        {
            using var package = JsonDocument.Parse(await File.ReadAllTextAsync(npmPackage, cancellationToken));

            npmVersion = package.RootElement.TryGetProperty("version", out var v)
                ? v.GetString()
                : null;
        }
        else if (File.Exists(npm))
        {
            npmVersion = await TryGetOutput(npm, ["--version"], PathWith(binDirectory), cancellationToken);
        }

        return new(binDirectory, version, npmVersion, "");
    }

    private async Task InstallNode(CancellationToken cancellationToken)
    {
        var arch = RuntimeInformation.OSArchitecture switch
        {
            Architecture.X64 => "x64",
            Architecture.Arm64 => "arm64",
            var other => throw new StepFailedException($"No Node build for {other}"),
        };

        var platform = IsWindows
            ? "win"
            : RuntimeInformation.IsOSPlatform(OSPlatform.OSX)
                ? "darwin"
                : "linux";

        var baseName = $"node-v{NodeVersion}-{platform}-{arch}";
        var archiveName = baseName + (IsWindows ? ".zip" : ".tar.xz");
        var baseUrl = $"https://nodejs.org/dist/v{NodeVersion}/";

        var staging = Path.Combine(ToolsDirectory, ".staging");
        DeleteDirectory(staging);
        Directory.CreateDirectory(staging);

        var archive = Path.Combine(staging, archiveName);
        await Download(baseUrl + archiveName, archive, cancellationToken);

        // The archive must match nodejs.org's published checksum
        var sums = await DownloadString(baseUrl + "SHASUMS256.txt", cancellationToken);

        var expected = sums
                           .Split('\n')
                           .Select(line => line.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                           .FirstOrDefault(parts => parts.Length is 2 && parts[1] == archiveName)
                           ?[0] ??
                       throw new StepFailedException($"{archiveName} isn't in SHASUMS256.txt");

        if (!string.Equals(Sha256Of(archive), expected, StringComparison.OrdinalIgnoreCase))
            throw new StepFailedException($"{archiveName} doesn't match its published SHA-256");

        Logger.LogInformation("Extracting Node {Version}", NodeVersion);

        if (IsWindows)
            System.IO.Compression.ZipFile.ExtractToDirectory(archive, staging);
        else
            await Run("tar", ["-xJf", archive, "-C", staging], cancellationToken: cancellationToken);

        DeleteDirectory(NodeDirectory);
        Directory.Move(Path.Combine(staging, baseName), NodeDirectory);
        DeleteDirectory(staging);

        Logger.LogInformation("Node {Version} installed into {NodeDirectory}", NodeVersion, NodeDirectory);
    }

    // ---- Flutter -----------------------------------------------------------------------------------------------

    private string FlutterDirectory => Path.Combine(ToolsDirectory, "flutter");

    private string FlutterCommandIn(string flutterDirectory) =>
        Path.Combine(flutterDirectory,
            "bin",
            IsWindows
                ? "flutter.bat"
                : "flutter");

    /// <summary>
    ///     The Flutter on the PATH when it is exactly the pinned version; otherwise a clone of the pinned tag in the
    ///     tools directory. A global Flutter is never changed.
    /// </summary>
    private async Task<FlutterTool> EnsureFlutter(CancellationToken cancellationToken)
    {
        if (FindOnPath("flutter") is { } pathFlutter &&
            await ProbeFlutter(pathFlutter, cancellationToken) is { } onPath &&
            onPath.Version == FlutterVersion)
        {
            Logger.LogInformation("Using Flutter {Version} from the PATH ({Path})", onPath.Version, pathFlutter);

            return onPath with { Source = "PATH" };
        }

        var command = FlutterCommandIn(FlutterDirectory);

        var installed = File.Exists(command)
            ? await ProbeFlutter(command, cancellationToken)
            : null;

        if (installed?.Version == FlutterVersion)
            return installed with { Source = FlutterDirectory };

        Logger.LogInformation("Installing Flutter {Version} into {FlutterDirectory}", FlutterVersion, FlutterDirectory);

        DeleteDirectory(FlutterDirectory);

        await Run("git",
            [
                "clone",
                "--depth", "1",
                "--branch", FlutterVersion,
                "--config", "advice.detachedHead=false",
                "https://github.com/flutter/flutter.git",
                FlutterDirectory,
            ],
            cancellationToken: cancellationToken);

        // The first run downloads the Dart SDK and the engine artifacts
        await Run(command, ["--version"], cancellationToken: cancellationToken);

        installed = await ProbeFlutter(command, cancellationToken);

        if (installed?.Version != FlutterVersion)
            throw new StepFailedException(
                $"Flutter in {FlutterDirectory} reports {installed?.Version ?? "nothing"}, not {FlutterVersion}");

        return installed with { Source = FlutterDirectory };
    }

    private async Task<FlutterTool?> ProbeFlutter(string command, CancellationToken cancellationToken)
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

    // ---- Packages and the PATH ---------------------------------------------------------------------------------

    /// <summary>
    ///     <c>npm ci</c> for the workspace and <c>flutter pub get</c> for each Flutter package, each skipped when
    ///     its manifest or lockfile doesn't exist yet.
    /// </summary>
    private async Task RestorePackages(NodeTool node, string? flutterCommand, CancellationToken cancellationToken)
    {
        if (File.Exists(Path.Combine(RepositoryRoot, "package.json")) &&
            File.Exists(Path.Combine(RepositoryRoot, "package-lock.json")))
        {
            Logger.LogInformation("Installing the npm workspace");

            await Run(NpmIn(node.BinDirectory),
                ["ci", "--no-fund", "--no-audit"],
                environment: PathWith(node.BinDirectory),
                cancellationToken: cancellationToken);
        }
        else
        {
            Logger.LogInformation("No package.json and package-lock.json yet: skipping npm ci");
        }

        if (flutterCommand is null)
            return;

        var pubspecs = FindPubspecs(RepositoryRoot, 4).ToList();

        if (pubspecs.Count is 0)
            Logger.LogInformation("No pubspec.yaml yet: skipping flutter pub get");

        foreach (var pubspec in pubspecs)
        {
            Logger.LogInformation("flutter pub get in {Directory}", Path.GetDirectoryName(pubspec));

            await Run(flutterCommand,
                ["pub", "get"],
                Path.GetDirectoryName(pubspec),
                cancellationToken: cancellationToken);
        }
    }

    private static IEnumerable<string> FindPubspecs(string directory, int depth)
    {
        var pubspec = Path.Combine(directory, "pubspec.yaml");

        if (File.Exists(pubspec))
            yield return pubspec;

        if (depth is 0)
            yield break;

        foreach (var child in Directory.EnumerateDirectories(directory))
        {
            var name = Path.GetFileName(child);

            if (name.StartsWith('.') || name is "node_modules" or "build" or "bin" or "obj")
                continue;

            foreach (var found in FindPubspecs(child, depth - 1))
                yield return found;
        }
    }

    /// <summary>
    ///     Records the tools' directories in <c>paths.txt</c> in the tools directory, for the bootstraps to put on the
    ///     PATH, and on GitHub Actions appends them to <c>$GITHUB_PATH</c> as well.
    /// </summary>
    private void WritePathDirectories(List<string> directories)
    {
        var distinct = directories.Distinct().ToList();

        File.WriteAllLines(Path.Combine(ToolsDirectory, PathsFileName), distinct);

        if (Environment.GetEnvironmentVariable("GITHUB_PATH") is { Length: > 0 } githubPath)
            File.AppendAllLines(githubPath, distinct);
    }

    private sealed record NodeTool(string BinDirectory, string Version, string? NpmVersion, string Source);

    private sealed record FlutterTool(string Command, string Version, string? DartVersion, string Source);

    private sealed record ToolReport(string Tool, string? Version, string? Pinned, string Source)
    {
        public bool Exact { get; init; } = true;

        public bool IsOk => Version is not null && (Pinned is null || !Exact || Version == Pinned);

        public override string ToString() =>
            $"  {(IsOk ? "ok " : "BAD")}  {Tool,-9} {Version ?? "missing",-12} {(Pinned is null ? "" : $"(pinned {Pinned})"),-20} {Source}";
    }
}
