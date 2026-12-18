namespace Atom.Helpers;

/// <summary>
///     Finds, runs and installs the tools the repository pins. Everything Atom installs goes into one directory,
///     <see cref="ToolsDirectory" />, and nothing outside it is ever changed.
/// </summary>
internal interface IDevToolsHelper : IBuildAccessor
{
    /// <summary>The environment variable that moves the tools directory out of the repository.</summary>
    const string ToolsDirectoryVariable = "PASSEL_TOOLS_DIR";

    /// <summary>Set to <c>0</c> to skip Flutter and the mobile app's packages.</summary>
    const string SetupMobileVariable = "PASSEL_SETUP_MOBILE";

    /// <summary>The file, inside the tools directory, that lists the directories the bootstraps put on the PATH.</summary>
    const string PathsFileName = "paths.txt";

    private static readonly HttpClient Http = new()
    {
        Timeout = TimeSpan.FromMinutes(10),
        DefaultRequestHeaders = { { "User-Agent", "passel-setup" } },
    };

    static bool IsWindows => RuntimeInformation.IsOSPlatform(OSPlatform.Windows);

    /// <summary>
    ///     The repository's root directory: the nearest directory, from the current one up, that holds both
    ///     <c>global.json</c> and the <c>_atom</c> project. Atom's own root looks for a <c>.git</c> directory, which a
    ///     git worktree doesn't have (its <c>.git</c> is a file), so in a worktree it finds the main checkout instead;
    ///     that is the fallback here.
    /// </summary>
    string RepositoryRoot
    {
        get
        {
            for (var dir = new DirectoryInfo(Environment.CurrentDirectory); dir is not null; dir = dir.Parent)
                if (File.Exists(Path.Combine(dir.FullName, "global.json")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "_atom")))
                    return dir.FullName;

            return RootedFileSystem.AtomRootDirectory.Path;
        }
    }

    /// <summary>
    ///     <c>$PASSEL_TOOLS_DIR</c> when it is set, otherwise <c>.tools/</c> in the repository.
    /// </summary>
    string ToolsDirectory =>
        Environment.GetEnvironmentVariable(ToolsDirectoryVariable) is { Length: > 0 } dir
            ? Path.GetFullPath(dir)
            : Path.Combine(RepositoryRoot, ".tools");

    bool SetupMobile => Environment.GetEnvironmentVariable(SetupMobileVariable) is not "0";

    /// <summary>
    ///     Looks <paramref name="command" /> up on the PATH, trying PATHEXT's extensions on Windows. Returns the
    ///     full path of the first match, or null.
    /// </summary>
    static string? FindOnPath(string command)
    {
        var extensions = IsWindows
            ? (Environment.GetEnvironmentVariable("PATHEXT") ?? ".COM;.EXE;.BAT;.CMD").Split(';',
                StringSplitOptions.RemoveEmptyEntries)
            : [""];

        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator,
                     StringSplitOptions.RemoveEmptyEntries))
        foreach (var extension in extensions)
        {
            string candidate;

            try
            {
                candidate = Path.Combine(dir.Trim('"'), command + extension);
            }
            catch (ArgumentException)
            {
                continue;
            }

            if (File.Exists(candidate))
                return candidate;
        }

        return null;
    }

    /// <summary>
    ///     The PATH with <paramref name="directories" /> in front, for child processes that need a tool's own
    ///     directory first (npm needs its node, for example).
    /// </summary>
    static Dictionary<string, string?> PathWith(params string[] directories) =>
        new()
        {
            ["PATH"] = string.Join(Path.PathSeparator,
                directories.Append(Environment.GetEnvironmentVariable("PATH") ?? "")),
        };

    /// <summary>Runs a command quietly and returns its trimmed output, or null if it can't run or fails.</summary>
    async Task<string?> TryGetOutput(
        string file,
        string[] args,
        Dictionary<string, string?>? environment = null,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var result = await ProcessRunner.RunAsync(new(file, CommandLine(args))
                {
                    WorkingDirectory = RepositoryRoot,
                    AllowFailedResult = true,
                    InvocationLogLevel = LogLevel.Debug,
                    OutputLogLevel = LogLevel.Debug,
                    ErrorLogLevel = LogLevel.Debug,
                    EnvironmentVariables = environment ?? [],
                },
                cancellationToken);

            return result.ExitCode is 0
                ? result.Output.Trim()
                : null;
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            Logger.LogDebug(ex, "Could not run {File}", file);

            return null;
        }
    }

    /// <summary>Runs a command, showing its output, and fails the step if it fails.</summary>
    async Task Run(
        string file,
        string[] args,
        string? workingDirectory = null,
        Dictionary<string, string?>? environment = null,
        CancellationToken cancellationToken = default) =>
        await ProcessRunner.RunAsync(new(file, CommandLine(args))
            {
                WorkingDirectory = workingDirectory ?? RepositoryRoot,
                OutputLogLevel = LogLevel.Information,
                ErrorLogLevel = LogLevel.Information,
                EnvironmentVariables = environment ?? [],
            },
            cancellationToken);

    /// <summary>
    ///     bash: on Windows Git's, beside git.exe, since the bash.exe in System32 is WSL's and sees another file system.
    /// </summary>
    static string Bash
    {
        get
        {
            if (!IsWindows)
                return "bash";

            // git.exe is in Git\cmd, or Git\mingw64\bin when run from Git Bash; bash.exe is in Git\bin
            if (FindOnPath("git") is { } git)
                foreach (var up in new[] { "..", Path.Combine("..", "..") })
                {
                    var gitBash = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(git)!, up, "bin", "bash.exe"));

                    if (File.Exists(gitBash))
                        return gitBash;
                }

            throw new StepFailedException("Git's bash was not found beside git.exe; install Git for Windows");
        }
    }

    /// <summary>
    ///     Joins arguments into one command line, quoting each as .NET splits it again on every platform (the
    ///     Windows C runtime's rules). Invex.Process's string[] overload joins them with bare spaces, so an argument
    ///     with a space or a quote would otherwise be split. Empty and blank arguments are dropped, as that overload
    ///     drops them, so an optional argument can still be passed as an empty string.
    /// </summary>
    static string CommandLine(IEnumerable<string> args) =>
        string.Join(' ', args.Where(arg => !string.IsNullOrWhiteSpace(arg)).Select(QuoteArgument));

    private static string QuoteArgument(string arg)
    {
        if (!arg.Any(c => c is ' ' or '\t' or '\n' or '\v' or '"'))
            return arg;

        var quoted = new System.Text.StringBuilder("\"");
        var backslashes = 0;

        foreach (var c in arg)
        {
            if (c == '\\')
            {
                backslashes++;

                continue;
            }

            // Backslashes are literal unless a quote follows them: then each is doubled, and the quote escaped
            quoted.Append('\\', c == '"' ? backslashes * 2 + 1 : backslashes);
            backslashes = 0;
            quoted.Append(c);
        }

        // Before the closing quote, every backslash is doubled
        quoted.Append('\\', backslashes * 2);

        return quoted.Append('"').ToString();
    }

    /// <summary>Downloads <paramref name="url" /> to <paramref name="destination" />.</summary>
    async Task Download(string url, string destination, CancellationToken cancellationToken)
    {
        Logger.LogInformation("Downloading {Url}", url);

        using var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        response.EnsureSuccessStatusCode();

        await using var file = File.Create(destination);
        await response.Content.CopyToAsync(file, cancellationToken);
    }

    async Task<string> DownloadString(string url, CancellationToken cancellationToken) =>
        await Http.GetStringAsync(url, cancellationToken);

    static string Sha256Of(string file)
    {
        using var stream = File.OpenRead(file);

        return Convert.ToHexStringLower(SHA256.HashData(stream));
    }

    /// <summary>Deletes a directory the tools directory owns, clearing read-only flags that git leaves behind.</summary>
    static void DeleteDirectory(string directory)
    {
        if (!Directory.Exists(directory))
            return;

        // Only Windows refuses to delete read-only files; on Linux, following a dangling symlink here would throw
        if (IsWindows)
            foreach (var file in Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories))
                File.SetAttributes(file, FileAttributes.Normal);

        Directory.Delete(directory, true);
    }
}
