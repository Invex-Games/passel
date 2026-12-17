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
///         GitVersion's build version is deliberately not turned on yet: GitVersion fails before the first commit, in
///         a worktree and in a shallow clone, and nothing needs a version until the release targets arrive.
///     </para>
/// </remarks>
[BuildDefinition]
[GenerateEntryPoint]
internal interface IBuild : IWorkflowBuildDefinition,
    IGitHubWorkflows,
    ISetupDevEnvironment,
    INpmWorkspace,
    IApi,
    IMobileApp
{
    IReadOnlyList<WorkflowDefinition> IWorkflowBuildDefinition.Workflows =>
    [
        new("Validate")
        {
            Triggers = [WorkflowTriggers.PullIntoMain, WorkflowTriggers.Manual],
            Targets = CiTargets,
            Types = [WorkflowTypes.GitHub.Action],
            Options = [Ci.CancelSupersededRuns],
        },
        new("Build")
        {
            Triggers = [WorkflowTriggers.PushToMain, WorkflowTriggers.Manual],
            Targets = CiTargets,
            Types = [WorkflowTypes.GitHub.Action],
            Options = [Ci.QueueRuns],
        },
    ];

    /// <summary>
    ///     Every build and test target, each in its own job on a fresh Linux runner. The jobs don't depend on each
    ///     other, so they run in parallel.
    /// </summary>
    private static List<WorkflowTargetDefinition> CiTargets =>
    [
        new(nameof(BuildApi)) { Options = Ci.Steps(mobile: false) },
        new(nameof(TestApi)) { Options = Ci.Steps(mobile: false) },
        new(nameof(BuildWeb)) { Options = Ci.Steps(mobile: false) },
        new(nameof(TestWeb)) { Options = Ci.Steps(mobile: false) },
        new(nameof(TestMobile)) { Options = Ci.Steps(mobile: true) },
        new(nameof(BuildMobile)) { Options = [..Ci.Steps(mobile: true), Ci.SetupJava] },
    ];
}
