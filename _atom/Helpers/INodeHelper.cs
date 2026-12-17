namespace Atom.Helpers;

/// <summary>
///     Finds the pinned Node and npm: the ones on the PATH when both are exactly the pinned versions, otherwise the
///     ones <c>SetupDevEnvironment</c> installed into the tools directory. Shared by the setup target, which
///     installs them, and the npm workspace's targets, which only run them.
/// </summary>
internal interface INodeHelper : IDevToolsHelper
{
    [ParamDefinition("npm-version", "The npm version installed into the pinned Node")]
    string NpmVersion => GetParam(() => NpmVersion, "12.2.3");

    /// <summary>The Node version, from <c>.node-version</c>, which <c>actions/setup-node</c> reads too.</summary>
    string NodeVersion => File.ReadAllText(Path.Combine(RepositoryRoot, ".node-version")).Trim().TrimStart('v');

    /// <summary>Where <c>SetupDevEnvironment</c> installs Node when the one on the PATH isn't the pinned one.</summary>
    string NodeDirectory => Path.Combine(ToolsDirectory, "node");

    static string NodeBinDirectoryOf(string nodeDirectory) =>
        IsWindows
            ? nodeDirectory
            : Path.Combine(nodeDirectory, "bin");

    static string NpmIn(string binDirectory) =>
        Path.Combine(binDirectory,
            IsWindows
                ? "npm.cmd"
                : "npm");

    /// <summary>The Node on the PATH, when both it and its npm are the pinned versions.</summary>
    async Task<NodeTool?> FindPinnedNodeOnPath(CancellationToken cancellationToken) =>
        FindOnPath("node") is { } pathNode &&
        await ProbeNode(Path.GetDirectoryName(pathNode)!, cancellationToken) is { } onPath &&
        onPath.Version == NodeVersion &&
        onPath.NpmVersion == NpmVersion
            ? onPath with { Source = "PATH" }
            : null;

    /// <summary>
    ///     The pinned Node and npm, from the PATH or the tools directory, without installing anything. Fails, saying
    ///     to run <c>SetupDevEnvironment</c>, when neither has them.
    /// </summary>
    async Task<NodeTool> RequirePinnedNode(CancellationToken cancellationToken)
    {
        if (await FindPinnedNodeOnPath(cancellationToken) is { } onPath)
            return onPath;

        var installed = await ProbeNode(NodeBinDirectoryOf(NodeDirectory), cancellationToken);

        if (installed?.Version == NodeVersion && installed.NpmVersion == NpmVersion)
            return installed with { Source = NodeDirectory };

        throw new StepFailedException(
            $"Node {NodeVersion} with npm {NpmVersion} isn't on the PATH or in {NodeDirectory}: " +
            "run `dotnet atom SetupDevEnvironment` first");
    }

    /// <summary>Runs npm from the pinned Node, with that Node first on the PATH, in the repository's root.</summary>
    async Task RunNpm(NodeTool node, string[] args, CancellationToken cancellationToken) =>
        await Run(NpmIn(node.BinDirectory),
            args,
            environment: PathWith(node.BinDirectory),
            cancellationToken: cancellationToken);

    /// <summary>The Node and npm in <paramref name="binDirectory" />, or null if there is no Node there.</summary>
    async Task<NodeTool?> ProbeNode(string binDirectory, CancellationToken cancellationToken)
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
}

/// <summary>A Node, the npm installed into it, and where it was found.</summary>
internal sealed record NodeTool(string BinDirectory, string Version, string? NpmVersion, string Source);
