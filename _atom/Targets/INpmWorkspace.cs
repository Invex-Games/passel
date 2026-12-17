namespace Atom.Targets;

/// <summary>
///     Builds and tests the npm workspace (<c>packages/*</c> and <c>apps/*</c>) with the pinned Node and npm. Each
///     target runs the workspace's own script, so <c>npm run build</c> and <c>npm test</c> at the root do the same.
///     Neither installs anything: <c>SetupDevEnvironment</c> installs Node and npm and runs <c>npm ci</c>.
/// </summary>
internal interface INpmWorkspace : INodeHelper
{
    Target BuildWeb =>
        t => t
            .DescribedAs("Builds and type-checks every package and app in the npm workspace")
            .Executes(async cancellationToken =>
                await RunWorkspaceScript(["run", "build"], cancellationToken));

    Target TestWeb =>
        t => t
            .DescribedAs("Runs the npm workspace's tests, including the check that generated files are up to date")
            .Executes(async cancellationToken =>
                await RunWorkspaceScript(["test"], cancellationToken));

    private async Task RunWorkspaceScript(string[] args, CancellationToken cancellationToken)
    {
        var node = await RequirePinnedNode(cancellationToken);

        if (!Directory.Exists(Path.Combine(RepositoryRoot, "node_modules")))
            throw new StepFailedException(
                "The npm workspace isn't installed: run `dotnet atom SetupDevEnvironment` first");

        Logger.LogInformation("npm {Args}, with Node {Version} from {Source}",
            string.Join(' ', args),
            node.Version,
            node.Source);

        await RunNpm(node, args, cancellationToken);
    }
}
