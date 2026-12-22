namespace Atom;

/// <summary>
///     Passel's build definition. Every build, test and setup step is a target here, run with
///     <c>dotnet atom &lt;Target&gt;</c> locally and in CI. The GitHub workflows in <c>.github/workflows</c> are
///     generated from <see cref="IWorkflowBuildDefinition.Workflows" />: never edit them by hand.
/// </summary>
/// <remarks>
///     <para>
///         Any run without <c>--headless</c> regenerates the workflows, and a run with it (as in CI) fails when the
///         committed ones are out of date. Regenerate with <c>dotnet atom Gen</c> and commit the result.
///     </para>
///     <para>
///         GitVersion's build version is deliberately not turned on for the whole build: GitVersion fails in a
///         worktree and in a shallow clone. Only <c>PublishImages</c> needs a version, and it runs GitVersion itself, in
///         a job that checks out the full history; <c>PublishApk</c> takes the version it hands on.
///     </para>
/// </remarks>
[BuildDefinition]
[GenerateEntryPoint]
internal interface IBuild : IWorkflowBuildDefinition,
    IGitHubWorkflows,
    IDotnetUserSecrets,
    ISetupDevEnvironment,
    INpmWorkspace,
    IApi,
    IMobileApp,
    IAndroidRelease,
    IDeploy
{
    IReadOnlyList<WorkflowDefinition> IWorkflowBuildDefinition.Workflows =>
    [
        new("Validate")
        {
            Triggers = [WorkflowTriggers.PullIntoMain, WorkflowTriggers.Manual],
            Targets =
            [
                ..CiTargets,
                // A fixed version: GitVersion can't read a pull request's shallow checkout, and nothing is pushed
                new(nameof(BuildImages))
                {
                    Options = [..Ci.Steps(mobile: false), BuildOptions.Inject.Param(nameof(ImageTag), "0.0.0-validate")],
                },
            ],
            Types = [WorkflowTypes.GitHub.Action],
            Options = [Ci.CancelSupersededRuns],
        },
        // Every push to main: the same jobs, then the images are published and deployed to production. Production's
        // required reviewer approves each deploy before its job starts (docs/deploying.md)
        new("Build")
        {
            Triggers = [WorkflowTriggers.PushToMain, WorkflowTriggers.Manual],
            Targets =
            [
                ..CiTargets,
                new(nameof(PublishImages))
                {
                    Options =
                    [
                        ..Ci.Steps(mobile: false, fullHistory: true),
                        BuildOptions.GitHub.TokenPermissions.Set(new Permissions.Exact(new()
                        {
                            Contents = PermissionsLevel.Read,
                            Packages = PermissionsLevel.Write,
                        })),
                        BuildOptions.Inject.Secret(nameof(GithubToken)),
                        BuildOptions.Inject.Param(nameof(PushImages), "true"),
                    ],
                },
                new(nameof(Deploy)) { Options = DeployOptions },
                // Beside Deploy, after PublishImages: the release APK, signed with the release key, on a GitHub Release.
                // In production, whose required reviewer approves it and whose keystore secrets only it sees. It has no
                // Gradle cache on purpose: Ci.CacheGradle says why
                new(nameof(PublishApk))
                {
                    Options =
                    [
                        ..Ci.Steps(mobile: true),
                        Ci.SetupJava,
                        BuildOptions.Deploy.ToEnvironment("production"),
                        BuildOptions.GitHub.TokenPermissions.Set(new Permissions.Exact(new()
                        {
                            Contents = PermissionsLevel.Write,
                        })),
                        BuildOptions.Inject.Secret(nameof(AndroidKeystoreBase64)),
                        BuildOptions.Inject.Secret(nameof(AndroidKeystorePassword)),
                        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(AndroidKeyAlias)),
                        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(GoogleWebClientId)),
                        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(FirebaseAndroidAppId)),
                        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(FirebaseAndroidApiKey)),
                        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(FirebaseProjectNumber)),
                        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(FirebaseProjectId)),
                        BuildOptions.Inject.Secret(nameof(GithubToken)),
                        BuildOptions.Inject.Param(nameof(PublishApkRelease), "true"),
                    ],
                },
            ],
            Types = [WorkflowTypes.GitHub.Action],
            Options = [Ci.QueueRuns],
        },
        // By hand only: back to the release before the current one, in the same environment and through the same gate
        new("Rollback")
        {
            Triggers = [WorkflowTriggers.Manual],
            Targets = [new(nameof(Rollback)) { Options = DeployOptions }],
            Types = [WorkflowTypes.GitHub.Action],
            // One at a time, and never cancelled half-way
            Options = [Ci.QueueRuns],
        },
    ];

    /// <summary>
    ///     Every build and test target, each in its own job on a fresh Linux runner. The jobs don't depend on each
    ///     other, so they run in parallel.
    /// </summary>
    private static List<WorkflowTargetDefinition> CiTargets =>
        [..TestTargets, new(nameof(TestDeploy)) { Options = Ci.Steps(mobile: false) }];

    /// <summary>
    ///     The deploy and rollback jobs: in the production environment, whose required reviewer approves them and whose
    ///     secret and variables only they see, on the tailnet, with the deploy key.
    /// </summary>
    private static IReadOnlyList<IBuildOption> DeployOptions =>
    [
        ..Ci.Steps(mobile: false),
        BuildOptions.Deploy.ToEnvironment("production"),
        BuildOptions.GitHub.TokenPermissions.Set(new Permissions.Exact(new()
        {
            Contents = PermissionsLevel.Read,
            IdTokens = PermissionsLevel.Write,
        })),
        Ci.JoinTailnet,
        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(DeployHost)),
        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(DeployUser)),
        BuildOptions.Inject.ParamFromWorkflowEnvironment(nameof(DeployKnownHosts)),
        BuildOptions.Inject.Secret(nameof(DeploySshKey)),
    ];

    private static List<WorkflowTargetDefinition> TestTargets =>
    [
        new(nameof(BuildApi)) { Options = Ci.Steps(mobile: false) },
        new(nameof(TestApi)) { Options = Ci.Steps(mobile: false) },
        new(nameof(BuildWeb)) { Options = Ci.Steps(mobile: false) },
        new(nameof(TestWeb)) { Options = Ci.Steps(mobile: false) },
        new(nameof(TestMobile)) { Options = Ci.Steps(mobile: true) },
        new(nameof(BuildMobile))
        {
            Options = [..Ci.Steps(mobile: true), Ci.SetupJava, Ci.CacheGradle, Ci.ThenRun(nameof(TestMobileKotlin))],
        },
    ];
}
