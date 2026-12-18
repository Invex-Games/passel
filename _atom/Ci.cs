namespace Atom;

/// <summary>
///     The steps and options the generated GitHub workflows share. Every action is pinned to a full commit SHA, with
///     its release tag in the step's name.
/// </summary>
/// <remarks>
///     Atom's own checkout step is turned off, because Atom writes it with a tag (<c>actions/checkout@v6</c>) rather
///     than a SHA, and no <c>SetupDotnetStep</c> is used for the same reason.
/// </remarks>
internal static class Ci
{
    // Bump these together with the tag in the step names below.
    private const string Checkout = "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1";
    private const string CheckoutTag = "v7.0.1";
    private const string SetupDotnet = "actions/setup-dotnet@0f4a354dd5547a28c70b7853dbd95d5b67886e73";
    private const string SetupDotnetTag = "v6.1.0";
    private const string SetupJavaAction = "actions/setup-java@d1374f8ac74474200d16ef8ecee22c7ae7a51880";
    private const string SetupJavaTag = "v6.3.0";
    private const string Tailscale = "tailscale/github-action@064b10558093f38325e838ddea35486bdc6b1d5c";
    private const string TailscaleTag = "v4.4.0";

    /// <summary>
    ///     Cancels a pull request's run when a newer commit supersedes it.
    /// </summary>
    public static readonly IBuildOption CancelSupersededRuns =
        BuildOptions.GitHub.Concurrency.Set($"{Tex.GitHub.Workflow}-{Tex.GitHub.Ref}", true);

    /// <summary>
    ///     Runs pushes to <c>main</c> one at a time and never cancels a running one, since later jobs on <c>main</c>
    ///     will deploy. GitHub keeps one waiting run per group, so a newer push replaces a run that hasn't started.
    /// </summary>
    public static readonly IBuildOption QueueRuns =
        BuildOptions.GitHub.Concurrency.Set($"{Tex.GitHub.Workflow}-{Tex.GitHub.Ref}", false);

    /// <summary>
    ///     The steps before the target: check out, set up the .NET SDK that <c>global.json</c> names, and run the
    ///     bootstrap, which installs the pinned Node, npm and (for the mobile jobs) Flutter and restores packages.
    /// </summary>
    /// <remarks>
    ///     The bootstrap runs <c>SetupDevEnvironment</c> with <c>--headless</c>. Without it Atom would regenerate the
    ///     workflows on the runner, and the target step could no longer tell that the committed ones are stale.
    /// </remarks>
    /// <param name="mobile">Whether the job needs Flutter.</param>
    /// <param name="fullHistory">Whether the job checks out every commit and tag, as GitVersion needs.</param>
    public static IReadOnlyList<IBuildOption> Steps(bool mobile, bool fullHistory = false) =>
    [
        // A named image rather than ubuntu-latest, so the JDK and Android SDK it ships don't move under the build
        BuildOptions.GitHub.RunsOn.FromLabel("ubuntu-24.04"),
        new GitHubCheckoutStep { Enabled = false },
        new GitHubCustomAdditionalStep
        {
            Order = -1000,
            Step = new Step.UsesStep
            {
                Name = $"Checkout ({CheckoutTag})",
                Uses = Checkout,
                With = fullHistory
                    ? new Dictionary<string, Template>
                    {
                        ["persist-credentials"] = "false",
                        ["fetch-depth"] = "0",
                    }
                    : new Dictionary<string, Template>
                    {
                        ["persist-credentials"] = "false",
                    },
            },
        },
        new GitHubCustomAdditionalStep
        {
            Order = -900,
            Step = new Step.UsesStep
            {
                Name = $"Setup .NET from global.json ({SetupDotnetTag})",
                Uses = SetupDotnet,
                With = new Dictionary<string, Template>
                {
                    ["global-json-file"] = "global.json",
                },
            },
        },
        new GitHubCustomAdditionalStep
        {
            Order = -100,
            Step = new Step.RunStep
            {
                Name = "Bootstrap",
                Run = ["bash eng/bootstrap.sh --headless"],
                Env = mobile
                    ? null
                    : new Dictionary<string, Template>
                    {
                        ["PASSEL_SETUP_MOBILE"] = "0",
                    },
            },
        },
    ];

    /// <summary>
    ///     A JDK for the APK build. The runner image already has the Android SDK, in <c>ANDROID_HOME</c>, and Gradle
    ///     downloads any platform or NDK the build needs that it lacks.
    /// </summary>
    public static readonly IBuildOption SetupJava = new GitHubCustomAdditionalStep
    {
        Order = -800,
        Step = new Step.UsesStep
        {
            Name = $"Setup Java 21 ({SetupJavaTag})",
            Uses = SetupJavaAction,
            With = new Dictionary<string, Template>
            {
                ["distribution"] = "temurin",
                ["java-version"] = "21",
            },
        },
    };

    /// <summary>
    ///     Joins the tailnet as a short-lived <c>tag:ci</c> node, which the tailnet's policy lets reach only the
    ///     server's SSH port. It authenticates with GitHub's OpenID Connect token, so no Tailscale secret exists: the
    ///     job needs <c>id-token: write</c>, and runs in the <c>production</c> environment, the only subject the
    ///     tailnet's credential trusts. The two values are environment variables there, not secrets.
    /// </summary>
    public static readonly IBuildOption JoinTailnet = new GitHubCustomAdditionalStep
    {
        Order = -50,
        Step = new Step.UsesStep
        {
            Name = $"Join the tailnet ({TailscaleTag})",
            Uses = Tailscale,
            With = new Dictionary<string, Template>
            {
                ["oauth-client-id"] = Tex.Variable("TS_OAUTH_CLIENT_ID"),
                ["audience"] = Tex.Variable("TS_AUDIENCE"),
                ["tags"] = "tag:ci",
                // DEPLOY_HOST is an address, so the tailnet's DNS isn't needed, and the smoke test resolves passel.link
                // publicly whatever the tailnet's DNS says
                ["args"] = "--accept-dns=false",
            },
        },
    };
}
