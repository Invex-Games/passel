namespace Atom;

/// <summary>
///     Passel's build definition. Every build, test and setup step is a target here, run with
///     <c>dotnet atom &lt;Target&gt;</c> locally and in CI.
/// </summary>
/// <remarks>
///     GitVersion's build version is deliberately not turned on yet: GitVersion fails before the first commit, in a
///     worktree and in a shallow clone, and nothing needs a version until the release targets arrive.
/// </remarks>
[BuildDefinition]
[GenerateEntryPoint]
internal interface IBuild : IBuildDefinition, ISetupDevEnvironment, INpmWorkspace, IApi, IMobileApp;
