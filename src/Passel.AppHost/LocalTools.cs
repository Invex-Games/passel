using Aspire.Hosting.JavaScript;

namespace Passel.AppHost;

/// <summary>
///     Runs the web app and the extension on the Node and npm that <c>dotnet atom SetupDevEnvironment</c> pinned,
///     not on whatever comes first on the PATH.
/// </summary>
internal static class LocalTools
{
    /// <summary>
    ///     Call after <c>WithNpm</c>. Runs the resource's npm from the tools directory (<c>PASSEL_TOOLS_DIR</c>,
    ///     relative to the repository root, where the bootstrap runs, or <c>.tools</c> in the repository) with that
    ///     directory's tools first on its PATH, so npm's scripts get the pinned Node too. When setup installed nothing
    ///     there (the tools on the PATH were already the pinned versions), the resource is left as it is.
    /// </summary>
    public static IResourceBuilder<T> WithPinnedNode<T>(this IResourceBuilder<T> resource, string appHostDirectory)
        where T : JavaScriptAppResource
    {
        var toolPaths = ToolPaths(appHostDirectory);

        var npm = toolPaths
            .Select(directory => Path.Join(directory,
                OperatingSystem.IsWindows()
                    ? "npm.cmd"
                    : "npm"))
            .FirstOrDefault(File.Exists);

        if (npm is null)
            return resource;

        var path = string.Join(Path.PathSeparator,
            toolPaths.Append(Environment.GetEnvironmentVariable("PATH") ?? "").Where(part => part.Length > 0));

        // The JavaScript integration starts the package manager its annotation names, so name npm by its full path.
        // AddViteApp and WithNpm each add one; replace them all.
        foreach (var existing in resource.Resource.Annotations.OfType<JavaScriptPackageManagerAnnotation>().ToList())
            resource.Resource.Annotations.Remove(existing);

        return resource
            .WithAnnotation(new JavaScriptPackageManagerAnnotation(npm, "run", null))
            .WithEnvironment("PATH", path);
    }

    /// <summary>
    ///     The directories listed in <c>paths.txt</c> in the tools directory, or none when there is no such file.
    /// </summary>
    static string[] ToolPaths(string appHostDirectory)
    {
        var repositoryRoot = Path.GetFullPath(Path.Join(appHostDirectory, "..", ".."));

        var toolsDirectory = Environment.GetEnvironmentVariable("PASSEL_TOOLS_DIR") is { Length: > 0 } configured
            ? Path.GetFullPath(configured, repositoryRoot)
            : Path.Join(repositoryRoot, ".tools");

        var pathsFile = Path.Join(toolsDirectory, "paths.txt");

        return File.Exists(pathsFile)
            ? File.ReadAllLines(pathsFile)
                .Select(line => line.Trim())
                .Where(line => line.Length > 0 && Directory.Exists(line))
                .ToArray()
            : [];
    }
}
