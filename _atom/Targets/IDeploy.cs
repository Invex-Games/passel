using System.Text.RegularExpressions;

namespace Atom.Targets;

/// <summary>
///     Deploys Passel to the owner's server and rolls it back (docs/deploying.md). Both reach the server over Tailscale
///     and SSH, with a key that can only run the deploy gate, <c>/usr/local/bin/passel-deploy-gate</c>, which accepts
///     <c>deploy &lt;version&gt; &lt;api-digest&gt; &lt;web-digest&gt;</c>, <c>rollback [&lt;version&gt;]</c> and
///     <c>status</c>. After either, the smoke test checks the live site; a deploy whose smoke test fails is rolled back,
///     unless another release has gone live since.
/// </summary>
internal interface IDeploy : IImages, ISmokeTestHelper
{
    [ParamDefinition("deploy-host", "The server's Tailscale address")]
    string? DeployHost => GetParam(() => DeployHost);

    [ParamDefinition("deploy-port", "The server's SSH port")]
    int DeployPort => GetParam(() => DeployPort, 22, value => int.TryParse(value, out var port) ? port : 22);

    [ParamDefinition("deploy-user", "The user the deploy key signs in as")]
    string? DeployUser => GetParam(() => DeployUser);

    [ParamDefinition("deploy-known-hosts", "The server's host key, as a known_hosts line")]
    string? DeployKnownHosts => GetParam(() => DeployKnownHosts);

    [SecretDefinition("deploy-ssh-key", "The deploy key, in OpenSSH format, which may only run the deploy gate")]
    string? DeploySshKey => GetParam(() => DeploySshKey);

    [ParamDefinition("smoke-url", "The site the smoke test checks")]
    string SmokeUrl => GetParam(() => SmokeUrl, "https://passel.link");

    [ParamDefinition("smoke-version", "The version the smoke test expects /api/health to report; any when unset")]
    string? SmokeVersion => GetParam(() => SmokeVersion);

    [ParamDefinition("smoke-connect-to",
        "host:port the smoke test connects to instead of smoke-url's host, as curl's --connect-to")]
    string? SmokeConnectTo => GetParam(() => SmokeConnectTo);

    [ParamDefinition("smoke-ca-cert", "A PEM root certificate the smoke test trusts too, such as a local Caddy's")]
    string? SmokeCaCert => GetParam(() => SmokeCaCert);

    /// <summary>The gate's last line on success.</summary>
    /// <summary>The gate's exit code for a rollback from a version that is no longer the current one.</summary>
    private const int NotRolledBack = 3;

    private static readonly Regex RunningPattern = new(@"^passel-deploy-gate: running (\S+?)\r?$",
        RegexOptions.Multiline | RegexOptions.CultureInvariant);

    Target Deploy =>
        t => t
            .DescribedAs("Deploys the published release to the server through the deploy gate, then smoke tests it")
            .ConsumesVariable(nameof(PublishImages), nameof(ReleaseVersion))
            .ConsumesVariable(nameof(PublishImages), nameof(ApiImageDigest))
            .ConsumesVariable(nameof(PublishImages), nameof(WebImageDigest))
            .RequiresParam(nameof(DeployHost))
            .RequiresParam(nameof(DeployUser))
            .RequiresParam(nameof(DeployKnownHosts))
            .RequiresParam(nameof(DeploySshKey))
            .UsesParam(nameof(DeployPort))
            .UsesParam(nameof(SmokeUrl))
            .UsesParam(nameof(SmokeConnectTo))
            .UsesParam(nameof(SmokeCaCert))
            .Executes(async cancellationToken =>
            {
                var version = ReleaseVersion ?? "";
                var api = ApiImageDigest ?? "";
                var web = WebImageDigest ?? "";

                // The gate checks the same; checking here fails before anything reaches the server
                if (!VersionPattern.IsMatch(version) || !DigestPattern.IsMatch(api) || !DigestPattern.IsMatch(web))
                    throw new StepFailedException(
                        $"PublishImages handed on no valid release: version '{version}', digests '{api}', '{web}'");

                Logger.LogInformation("Deploying {Version} (passel-api@{Api}, passel-web@{Web}) to {Host}",
                    version,
                    api,
                    web,
                    DeployHost);

                (await Gate(["deploy", version, api, web], cancellationToken)).ThrowIfFailed();

                try
                {
                    await RunSmokeTest(SmokeUrl, version, SmokeConnectTo, SmokeCaCert, cancellationToken);
                }
                catch (StepFailedException smoke)
                {
                    Logger.LogError("{Failure}; rolling back", smoke.Message);

                    string outcome;
                    string? restored = null;

                    try
                    {
                        // Only while this release is still the current one: a rollback or another deploy that ran
                        // during the smoke test stays as it is
                        var reply = await Gate(["rollback", version], cancellationToken);

                        if (reply.ExitCode == NotRolledBack)
                        {
                            outcome = $"Not rolled back: {version} is no longer the current release";
                        }
                        else
                        {
                            restored = reply.ThrowIfFailed().Running;
                            outcome = $"Rolled back to {restored ?? "the previous release"}";
                        }
                    }
                    catch (Exception rollback) when (rollback is not OperationCanceledException)
                    {
                        // The first deploy has no previous release; the smoke test's failure is still the news
                        outcome = $"Rolling back failed too, so {version} is still running: {rollback.Message}";
                    }

                    // Healthy containers don't prove the site works: the restored release gets the smoke test too
                    if (restored is not null)
                    {
                        try
                        {
                            await RunSmokeTest(SmokeUrl, restored, SmokeConnectTo, SmokeCaCert, cancellationToken);
                            outcome += ", which passed the smoke test";
                        }
                        catch (StepFailedException restoredSmoke)
                        {
                            outcome += $", which failed the smoke test too: {restoredSmoke.Message}";
                        }
                    }

                    throw new StepFailedException($"{smoke.Message}. {outcome}");
                }
            });

    Target Rollback =>
        t => t
            .DescribedAs("Rolls the server back to the release before the current one, then smoke tests it")
            .RequiresParam(nameof(DeployHost))
            .RequiresParam(nameof(DeployUser))
            .RequiresParam(nameof(DeployKnownHosts))
            .RequiresParam(nameof(DeploySshKey))
            .UsesParam(nameof(DeployPort))
            .UsesParam(nameof(SmokeUrl))
            .UsesParam(nameof(SmokeConnectTo))
            .UsesParam(nameof(SmokeCaCert))
            .Executes(async cancellationToken =>
            {
                // Without the version the smoke test can't tell the rollback happened
                var version = (await Gate(["rollback"], cancellationToken)).ThrowIfFailed().Running ??
                              throw new StepFailedException("The gate didn't say which release it rolled back to");

                (await Gate(["status"], cancellationToken)).ThrowIfFailed();
                await RunSmokeTest(SmokeUrl, version, SmokeConnectTo, SmokeCaCert, cancellationToken);
            });

    Target SmokeTest =>
        t => t
            .DescribedAs("Checks the live site: TLS, HSTS, /api/health, the privacy and terms pages, no dev sign-in, the refresh endpoint")
            .UsesParam(nameof(SmokeUrl))
            .UsesParam(nameof(SmokeVersion))
            .UsesParam(nameof(SmokeConnectTo))
            .UsesParam(nameof(SmokeCaCert))
            .Executes(async cancellationToken =>
                await RunSmokeTest(SmokeUrl, SmokeVersion, SmokeConnectTo, SmokeCaCert, cancellationToken));

    Target TestDeploy =>
        t => t
            .DescribedAs("Tests the deploy gate's checks and runs, lints the scripts, validates the compose files and " +
                         "the Caddyfiles, runs the monitoring stack and tests the log trim and the backup")
            .Executes(async cancellationToken =>
            {
                await Run(Bash, ["deploy/test/gate-tests.sh"], cancellationToken: cancellationToken);

                string[] scripts =
                [
                    "deploy/server/passel-deploy-gate",
                    "deploy/server/install.sh",
                    "deploy/server/db-roles.sh",
                    "deploy/server/passel-monitoring",
                    "deploy/server/passel-probe",
                    "deploy/server/passel-log-trim",
                    "deploy/server/passel-backup",
                    "deploy/test/gate-tests.sh",
                    "deploy/test/local-stack.sh",
                    "deploy/test/ssh-deploy.sh",
                    "deploy/test/fake-docker",
                    "deploy/test/monitoring-tests.sh",
                    "deploy/test/log-trim-tests.sh",
                    "deploy/test/backup-tests.sh",
                    "eng/bootstrap.sh",
                    "eng/cloud-setup.sh",
                ];

                if (FindOnPath("shellcheck") is not null)
                    await Run("shellcheck", ["--severity=warning", .. scripts], cancellationToken: cancellationToken);
                else if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true")
                    throw new StepFailedException("shellcheck is not installed");
                else
                    Logger.LogWarning("shellcheck is not installed, so the scripts were not linted");

                // The compose file, with a value for every variable it requires
                await Run("docker",
                    ["compose", "--file", "deploy/server/compose.yaml", "config", "--quiet"],
                    environment: new()
                    {
                        ["POSTGRES_PASSWORD"] = "x",
                        ["PASSEL_OWNER_DB_PASSWORD"] = "x",
                        ["PASSEL_API_DB_PASSWORD"] = "x",
                        ["PASSEL_IDS_ALPHABET"] = "x",
                        ["PASSEL_AUTH_SIGNING_KEY"] = "x",
                        ["PASSEL_API_IMAGE"] = "ghcr.io/invex-games/passel-api@sha256:" + new string('0', 64),
                        ["PASSEL_WEB_IMAGE"] = "ghcr.io/invex-games/passel-web@sha256:" + new string('0', 64),
                    },
                    cancellationToken: cancellationToken);

                // The monitoring's compose file, with the example env file in place of the server's
                await Run("docker",
                    ["compose", "--file", "deploy/monitoring/compose.yaml", "config", "--quiet"],
                    environment: new() { ["PASSEL_MONITORING_ENV"] = "../server/monitoring.env.example" },
                    cancellationToken: cancellationToken);

                // Both Caddyfiles, with the Caddy the web image is built on
                var deploy = Path.Combine(RepositoryRoot, "deploy");

                await Run("docker",
                    [
                        "run", "--rm", "--volume", $"{deploy}:/deploy:ro", "caddy:2-alpine", "sh", "-c",
                        "caddy validate --adapter caddyfile --config /deploy/images/web/Caddyfile && " +
                        "caddy validate --adapter caddyfile --config /deploy/caddy/passel.link.caddy",
                    ],
                    environment: new() { ["MSYS_NO_PATHCONV"] = "1" },
                    cancellationToken: cancellationToken);

                // The monitoring stack, run on this Docker: its configurations, its provisioning and its alert rules
                await Run(Bash, ["deploy/test/monitoring-tests.sh"], cancellationToken: cancellationToken);

                // The log trim, on fabricated logs and then on this Docker
                await Run(Bash, ["deploy/test/log-trim-tests.sh"], cancellationToken: cancellationToken);

                // The backup, against a throwaway PostgreSQL and a local restic repository instead of Azure
                await Run(Bash, ["deploy/test/backup-tests.sh"], cancellationToken: cancellationToken);
            });

    /// <summary>
    ///     Sends one request to the deploy gate over SSH and returns its exit code and the version it says is running,
    ///     if it says. The key and the host key are written to a private temporary directory and removed afterwards.
    /// </summary>
    private async Task<GateReply> Gate(string[] request, CancellationToken cancellationToken)
    {
        var directory = Directory.CreateTempSubdirectory("passel-deploy-");

        try
        {
            if (!OperatingSystem.IsWindows())
                File.SetUnixFileMode(directory.FullName,
                    UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);

            var keyFile = Path.Combine(directory.FullName, "id_deploy");
            var knownHostsFile = Path.Combine(directory.FullName, "known_hosts");

            await WritePrivateFile(keyFile, DeploySshKey!, cancellationToken);
            await WritePrivateFile(knownHostsFile, DeployKnownHosts!, cancellationToken);

            var result = await ProcessRunner.RunAsync(new("ssh",
                CommandLine([
                    "-o", "BatchMode=yes",
                    "-o", "IdentitiesOnly=yes",
                    "-o", "StrictHostKeyChecking=yes",
                    "-o", $"UserKnownHostsFile={knownHostsFile}",
                    "-o", "ConnectTimeout=30",
                    "-o", "ServerAliveInterval=30",
                    "-p", DeployPort.ToString(System.Globalization.CultureInfo.InvariantCulture),
                    "-i", keyFile,
                    "-T",
                    $"{DeployUser}@{DeployHost}",
                    // The gate reads the request from SSH_ORIGINAL_COMMAND: the words joined by single spaces
                    string.Join(' ', request),
                ]))
                {
                    WorkingDirectory = RepositoryRoot,
                    AllowFailedResult = true,
                    OutputLogLevel = LogLevel.Information,
                    // Compose writes its progress to stderr, which is not a warning
                    ErrorLogLevel = LogLevel.Information,
                },
                cancellationToken);

            var running = RunningPattern.Match(result.Output) is { Success: true } match
                ? match.Groups[1].Value
                : null;

            return new(string.Join(' ', request), result.ExitCode, running);
        }
        finally
        {
            directory.Delete(true);
        }
    }

    /// <summary>What the gate answered: 0 when it did what was asked, 2 when it refused, 3 when it didn't roll back.</summary>
    private sealed record GateReply(string Request, int ExitCode, string? Running)
    {
        public GateReply ThrowIfFailed() =>
            ExitCode == 0
                ? this
                : throw new StepFailedException(
                    $"The deploy gate answered '{Request}' with exit code {ExitCode}; its output is above");
    }

    private static async Task WritePrivateFile(string path, string content, CancellationToken cancellationToken)
    {
        // Created with the mode already set, so the content is never readable by others, not even briefly
        var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };

        if (!OperatingSystem.IsWindows())
            options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;

        await using (var stream = new FileStream(path, options))
        await using (var writer = new StreamWriter(stream))
        {
            // ssh refuses a key without its final newline
            await writer.WriteAsync(content.Replace("\r\n", "\n").TrimEnd('\n') + "\n");
        }
    }
}
