using System.Text.RegularExpressions;

namespace Atom.Targets;

/// <summary>
///     Builds Passel's two images from <c>deploy/images/</c>, and on <c>main</c> publishes them to
///     <c>ghcr.io/invex-games</c>: <c>passel-api</c> (the API, which also runs <c>db-migrate</c>) and <c>passel-web</c>
///     (the web app's static build, served by Caddy). Each is tagged with the version GitVersion gives the commit, and a
///     tag is never moved: a deploy names the images by digest, which <see cref="PublishImages" /> hands on to the
///     deploy job.
/// </summary>
internal interface IImages : IDevToolsHelper, IVariablesHelper
{
    static readonly string[] ImageNames = ["api", "web"];

    /// <summary>A semantic version without build metadata. The deploy gate checks the same pattern.</summary>
    static readonly Regex VersionPattern = new(
        @"^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})(-[0-9A-Za-z-]{1,32}(\.[0-9A-Za-z-]{1,32}){0,7})?$",
        RegexOptions.CultureInvariant);

    static readonly Regex DigestPattern = new("^sha256:[0-9a-f]{64}$", RegexOptions.CultureInvariant);

    [ParamDefinition("image-registry",
        "Where the images are pushed: ghcr.io/invex-games, or a local registry for a test")]
    string ImageRegistry => GetParam(() => ImageRegistry, "ghcr.io/invex-games");

    /// <summary>
    ///     GitVersion, run with <c>dotnet tool exec</c> rather than from the tool manifest: the .NET 11 SDK's
    ///     <c>dotnet tool restore</c> on Linux fails on this package beside the others.
    /// </summary>
    private const string GitVersionTool = "gitversion.tool@6.8.2";

    // Not named ImageVersion: Atom reads a parameter from the environment variable of its property's name first, and
    // GitHub's runners set ImageVersion to their own image's version
    [ParamDefinition("image-version", "The images' version; GitVersion's SemVer for the commit when unset")]
    string? ImageTag => GetParam(() => ImageTag);

    [ParamDefinition("push-images", "Whether PublishImages pushes; in CI only on a push to main")]
    bool PushImages => GetParam(() => PushImages, false, value => bool.TryParse(value, out var push) && push);

    [SecretDefinition("github-token", "The workflow's token, which may write the repository's packages")]
    string? GithubToken => GetParam(() => GithubToken);

    /// <summary>The version of the published release, written by PublishImages.</summary>
    [ParamDefinition("release-version", "The version of the release to deploy")]
    string? ReleaseVersion => GetParam(() => ReleaseVersion);

    [ParamDefinition("api-image-digest", "The digest of the API image to deploy")]
    string? ApiImageDigest => GetParam(() => ApiImageDigest);

    [ParamDefinition("web-image-digest", "The digest of the web image to deploy")]
    string? WebImageDigest => GetParam(() => WebImageDigest);

    Target BuildImages =>
        t => t
            .DescribedAs("Builds the API and web images, without pushing them")
            .UsesParam(nameof(ImageRegistry))
            .UsesParam(nameof(ImageTag))
            .Executes(async cancellationToken =>
            {
                var version = await ResolveImageVersion(cancellationToken);
                var revision = await Git(["rev-parse", "HEAD"], cancellationToken);

                foreach (var name in ImageNames)
                    await BuildImage(name, version, revision, cancellationToken);
            });

    Target PublishImages =>
        t => t
            .DescribedAs("Builds the API and web images and, with push-images, pushes them and hands on their digests")
            // Only a commit that passed every build and test gets a version. Locally, --skip leaves them out
            .DependsOn("BuildApi")
            .DependsOn("TestApi")
            .DependsOn("BuildWeb")
            .DependsOn("TestWeb")
            .DependsOn("TestMobile")
            // Its job in CI also runs TestMobileKotlin, which isn't named here: Atom would give it a job of its own
            .DependsOn("BuildMobile")
            .DependsOn("TestDeploy")
            .UsesParam(nameof(ImageRegistry))
            .UsesParam(nameof(ImageTag))
            .UsesParam(nameof(PushImages))
            .UsesParam(nameof(GithubToken))
            .ProducesVariable(nameof(ReleaseVersion))
            .ProducesVariable(nameof(ApiImageDigest))
            .ProducesVariable(nameof(WebImageDigest))
            .Executes(async cancellationToken =>
            {
                // A manual run of the Build workflow on another branch must not publish what main never had
                if (PushImages && Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true" &&
                    Environment.GetEnvironmentVariable("GITHUB_REF") != "refs/heads/main")
                    throw new StepFailedException(
                        $"Images are published from main only, not {Environment.GetEnvironmentVariable("GITHUB_REF")}");

                var version = await ResolveImageVersion(cancellationToken);
                var revision = await Git(["rev-parse", "HEAD"], cancellationToken);

                if (PushImages && ImageRegistry.StartsWith("ghcr.io/", StringComparison.Ordinal))
                    await LogInToGhcr(cancellationToken);

                var digests = new Dictionary<string, string>();

                foreach (var name in ImageNames)
                {
                    var reference = await BuildImage(name, version, revision, cancellationToken);

                    if (PushImages)
                        digests[name] = await Push(reference, revision, cancellationToken);
                }

                await WriteVariable(nameof(ReleaseVersion), version, cancellationToken);

                if (!PushImages)
                {
                    Logger.LogInformation("Built {Version}; not pushed (push-images is off)", version);

                    return;
                }

                await WriteVariable(nameof(ApiImageDigest), digests["api"], cancellationToken);
                await WriteVariable(nameof(WebImageDigest), digests["web"], cancellationToken);

                Logger.LogInformation("Published {Version}: passel-api@{Api}, passel-web@{Web}",
                    version,
                    digests["api"],
                    digests["web"]);
            });

    /// <summary>image-version when set, otherwise GitVersion's SemVer for the commit; checked against the gate's pattern.</summary>
    async Task<string> ResolveImageVersion(CancellationToken cancellationToken)
    {
        var version = string.IsNullOrWhiteSpace(ImageTag)
            ? await TryGetOutput("dotnet",
                ["tool", "exec", "--yes", GitVersionTool, "--", "/showvariable", "SemVer"],
                null,
                cancellationToken)
            : ImageTag.Trim();

        if (string.IsNullOrEmpty(version))
            throw new StepFailedException(
                "GitVersion gave no version. It needs a full clone (not a worktree or a shallow clone); " +
                "or set image-version");

        return VersionPattern.IsMatch(version) && version.Length <= 64
            ? version
            : throw new StepFailedException($"{version} is not a version the deploy gate accepts");
    }

    private async Task<string> BuildImage(
        string name,
        string version,
        string revision,
        CancellationToken cancellationToken)
    {
        var reference = $"{ImageRegistry}/passel-{name}:{version}";

        Logger.LogInformation("Building {Reference}", reference);

        // --pull brings the base images' patches in on every build
        await Run("docker",
            [
                "build",
                "--pull",
                "--file", $"deploy/images/{name}/Dockerfile",
                "--build-arg", $"VERSION={version}",
                "--build-arg", $"REVISION={revision}",
                "--tag", reference,
                ".",
            ],
            cancellationToken: cancellationToken);

        return reference;
    }

    /// <summary>
    ///     Pushes an image and returns its digest. A tag is never moved: if it is already in the registry, it must be
    ///     this commit's (a re-run, or a try that failed after it had published the tag), and its digest is used as it
    ///     is. So every try asks for the tag first.
    /// </summary>
    private async Task<string> Push(string reference, string revision, CancellationToken cancellationToken)
    {
        await TryRegistry($"push {reference}",
            async () =>
            {
                if (!await IsPublished(reference, cancellationToken))
                    return await DockerFailure(["push", "--quiet", reference], LogLevel.Information, cancellationToken);

                await UsePublished(reference, revision, cancellationToken);

                return null;
            },
            cancellationToken);

        // From here on only the local Docker is asked: a push and a pull both leave the digest with it
        var repository = reference[..reference.LastIndexOf(':')];

        var repoDigests = await TryGetOutput("docker",
            ["inspect", "--format", "{{json .RepoDigests}}", reference],
            null,
            cancellationToken);

        var digest = (repoDigests is null ? [] : JsonSerializer.Deserialize<string[]>(repoDigests) ?? [])
            .Where(line => line.StartsWith(repository + "@", StringComparison.Ordinal))
            .Select(line => line[(repository.Length + 1)..])
            .FirstOrDefault(DigestPattern.IsMatch);

        return digest ?? throw new StepFailedException($"No digest for {reference} after pushing it");
    }

    /// <summary>
    ///     Pulls the published image over the one just built, and fails the step unless it is from
    ///     <paramref name="revision" />.
    /// </summary>
    private async Task UsePublished(string reference, string revision, CancellationToken cancellationToken)
    {
        await TryRegistry($"pull {reference}",
            () => DockerFailure(["pull", "--quiet", reference], LogLevel.Information, cancellationToken),
            cancellationToken);

        // JSON rather than a template with spaces or quotes, which don't survive Windows' command line
        var labels = await TryGetOutput("docker",
            ["inspect", "--format", "{{json .Config.Labels}}", reference],
            null,
            cancellationToken);

        var published = labels is null
            ? null
            : JsonSerializer.Deserialize<Dictionary<string, string>>(labels)?
                .GetValueOrDefault("org.opencontainers.image.revision");

        if (published != revision)
            throw new StepFailedException(
                $"{reference} is already published from commit {published}; a version tag is never moved");

        Logger.LogInformation("{Reference} is already published from this commit; using it", reference);
    }

    /// <summary>
    ///     Whether the registry has the tag. Only an answer that the registry doesn't have it counts as no; any other
    ///     failure, a network error or a registry outage, is tried again and in the end fails the step, so that a tag
    ///     is never pushed over one the registry couldn't be asked about.
    /// </summary>
    /// <remarks>
    ///     <c>docker manifest inspect</c> reads nothing over plain HTTP: it says "no such manifest" for every tag in a
    ///     local registry without TLS.
    /// </remarks>
    private async Task<bool> IsPublished(string reference, CancellationToken cancellationToken)
    {
        var isPublished = false;

        await TryRegistry($"tell whether {reference} is already published",
            async () =>
            {
                var failure = await DockerFailure(["manifest", "inspect", reference], LogLevel.Debug, cancellationToken);
                isPublished = failure is null;

                // A tag or a package that isn't there. GHCR answers "denied" for a package that doesn't exist yet
                return failure is null || NotPublishedPattern.IsMatch(failure) ? null : failure;
            },
            cancellationToken);

        return isPublished;
    }

    private static readonly Regex NotPublishedPattern = new(
        @"no such manifest|manifest unknown|name unknown|not found|: denied",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private async Task LogInToGhcr(CancellationToken cancellationToken)
    {
        if (string.IsNullOrEmpty(GithubToken))
            throw new StepFailedException("Pushing to ghcr.io needs github-token");

        var actor = Environment.GetEnvironmentVariable("GITHUB_ACTOR") is { Length: > 0 } name
            ? name
            : "passel-ci";

        // The token goes to docker on stdin, never on a command line
        await TryRegistry("sign in to ghcr.io",
            () => RegistryFailure(new(Bash,
                    CommandLine(["-c", "printf '%s' \"$GHCR_TOKEN\" | docker login ghcr.io --username \"$1\" --password-stdin", "bash", actor]))
                {
                    EnvironmentVariables = new() { ["GHCR_TOKEN"] = GithubToken },
                    OutputLogLevel = LogLevel.Information,
                },
                cancellationToken),
            cancellationToken);
    }

    /// <summary>
    ///     Does something that needs the registry, again after a wait when it fails, as <see cref="RegistryRetry" />
    ///     decides, and fails the step with the registry's last answer when it gives up.
    /// </summary>
    /// <param name="what">What is done, to follow "Could not" in the log and in the error.</param>
    /// <param name="attempt">Does it once: null when it worked, otherwise the registry's answer.</param>
    /// <param name="cancellationToken">Ends the wait.</param>
    private async Task TryRegistry(string what, Func<Task<string?>> attempt, CancellationToken cancellationToken)
    {
        for (var tried = 1; await attempt() is { } answer; tried++)
        {
            if (RegistryRetry.WaitAfter(tried, answer) is not { } wait)
                throw new StepFailedException(
                    $"Could not {what}, after {tried} {(tried == 1 ? "try" : "tries")}. The last answer: {answer}");

            Logger.LogWarning("Could not {What} (try {Try} of {MaxTries}); trying again in {Seconds} seconds: {Answer}",
                what,
                tried,
                RegistryRetry.MaxTries,
                wait.TotalSeconds,
                answer);

            await Task.Delay(wait, cancellationToken);
        }
    }

    private Task<string?> DockerFailure(string[] args, LogLevel outputLogLevel, CancellationToken cancellationToken) =>
        RegistryFailure(new("docker", CommandLine(args)) { OutputLogLevel = outputLogLevel }, cancellationToken);

    /// <summary>Runs a command that asks the registry: null when it worked, otherwise what it printed.</summary>
    private async Task<string?> RegistryFailure(ProcessRunOptions command, CancellationToken cancellationToken)
    {
        var result = await ProcessRunner.RunAsync(command with
            {
                WorkingDirectory = RepositoryRoot,
                AllowFailedResult = true,
                ErrorLogLevel = command.OutputLogLevel,
            },
            cancellationToken);

        if (result.ExitCode == 0)
            return null;

        var answer = $"{result.Error} {result.Output}".Trim();

        return answer.Length > 0 ? answer : $"none, only exit code {result.ExitCode}";
    }

    async Task<string> Git(string[] args, CancellationToken cancellationToken) =>
        await TryGetOutput("git", args, null, cancellationToken) ??
        throw new StepFailedException($"git {string.Join(' ', args)} failed");
}
