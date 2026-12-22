using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.Logging;
using Testcontainers.PostgreSql;

[assembly: AssemblyFixture(typeof(Passel.Api.Tests.Infrastructure.ApiFixture))]

namespace Passel.Api.Tests.Infrastructure;

/// <summary>
///     One PostgreSQL 18 and one API for the whole test run. PostgreSQL runs in Docker through Testcontainers, unless
///     <c>PASSEL_TEST_POSTGRES</c> holds a connection string to use instead. The API listens on a free port with
///     Kestrel, so streaming, flushing and body limits behave as they do for real.
/// </summary>
/// <remarks>
///     Tests share the database and keep apart by signing in as their own development user: each user sees only its
///     own items and events.
/// </remarks>
public sealed class ApiFixture : IAsyncLifetime
{
    public const string ExternalPostgresVariable = "PASSEL_TEST_POSTGRES";

    private PostgreSqlContainer? _postgres;

    public string ConnectionString { get; private set; } = "";

    public ApiFactory Api { get; private set; } = null!;

    public async ValueTask InitializeAsync()
    {
        if (Environment.GetEnvironmentVariable(ExternalPostgresVariable) is { Length: > 0 } external)
        {
            ConnectionString = external;
        }
        else
        {
            _postgres = new PostgreSqlBuilder("postgres:18")
                .WithDatabase("passel")
                .Build();

            await _postgres.StartAsync();
            ConnectionString = _postgres.GetConnectionString();
        }

        await FakeGoogle.MetadataAddress();

        Api = new(ConnectionString, "Development");
        Api.StartServer();
    }

    public async ValueTask DisposeAsync()
    {
        await Api.DisposeAsync();

        if (_postgres is not null)
            await _postgres.DisposeAsync();
    }
}

/// <summary>The API on Kestrel, on a free port, in the given environment, with test settings.</summary>
public sealed class ApiFactory : WebApplicationFactory<Program>
{
    /// <summary>The ping interval in tests, short so that a test can wait for one.</summary>
    public static readonly TimeSpan PingInterval = TimeSpan.FromSeconds(2);

    private readonly string _connectionString;
    private readonly string _environment;
    private readonly ILoggerProvider? _logs;
    private readonly IReadOnlyDictionary<string, string>? _settings;

    /// <param name="logs">Also gets every log entry, the request log's included, when given.</param>
    /// <param name="settings">More settings, applied last, such as the client error endpoint's limits.</param>
    public ApiFactory(
        string connectionString,
        string environment,
        ILoggerProvider? logs = null,
        IReadOnlyDictionary<string, string>? settings = null)
    {
        _connectionString = connectionString;
        _environment = environment;
        _logs = logs;
        _settings = settings;
        UseKestrel(0);
    }

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment(_environment);

        // Settings, not app configuration, because Program reads them before it builds the app
        builder.UseSetting("ConnectionStrings:passel", _connectionString);
        builder.UseSetting("Events:PingInterval", PingInterval.ToString());
        // Quiet, but for a test that captures the logs: it sees everything at Information, as Production logs it
        builder.UseSetting("Logging:LogLevel:Default", _logs is null ? "Warning" : "Information");

        if (_logs is not null)
            builder.ConfigureLogging(logging => logging.AddProvider(_logs));

        // appsettings.json allows only production's host
        builder.UseSetting("AllowedHosts", "*");

        // Outside Development the alphabet is a secret; any valid one does here
        builder.UseSetting("Ids:Alphabet", "byYM6I1L4wosteTuPHmzrg9J78QdBUx5Gv3fiklEShjDVncXANqa2ZW0OCpFRK");

        // Outside Development the signing key is a secret; a new one per API here
        builder.UseSetting("Auth:SigningKey", Convert.ToBase64String(System.Security.Cryptography.RandomNumberGenerator.GetBytes(48)));

        // Google is the fake one, which Development may reach over http
        builder.UseSetting("Auth:Google:MetadataAddress", FakeGoogle.MetadataAddress().GetAwaiter().GetResult());

        // The shared database collects users from every run, so the signup cap is out of the way unless a test sets it
        builder.UseSetting("Signup:Cap", int.MaxValue.ToString(System.Globalization.CultureInfo.InvariantCulture));

        // Tests send and sign in far faster than anyone does, all from 127.0.0.1, so the limits are out of the way
        // unless a test sets them (RateLimitTests)
        builder.UseSetting("RateLimits:SendsPerMinute", "1000000");
        builder.UseSetting("RateLimits:SignInsPerAddressPerMinute", "1000000");
        builder.UseSetting("RateLimits:RefreshesPerAddressPerMinute", "1000000");
        builder.UseSetting("RateLimits:UploadsPerMinute", "1000000");

        // Each API keeps its files apart from every other's, and the machine's free space doesn't matter unless a test
        // says so
        builder.UseSetting("Files:Root", FilesRoot);
        builder.UseSetting("Files:MinFreeBytes", "0");

        for (var i = 0; i < FakeGoogle.ClientIds.Length; i++)
            builder.UseSetting($"Auth:Google:ClientIds:{i}", FakeGoogle.ClientIds[i]);

        foreach (var (key, value) in _settings ?? new Dictionary<string, string>())
            builder.UseSetting(key, value);
    }

    /// <summary>Where this API keeps its files, unless a setting names another directory. Deleted with it.</summary>
    public string FilesRoot { get; } = Path.Combine(Path.GetTempPath(), $"passel-files-{Guid.NewGuid():N}");

    public override async ValueTask DisposeAsync()
    {
        await base.DisposeAsync();

        if (Directory.Exists(FilesRoot))
            Directory.Delete(FilesRoot, recursive: true);

        GC.SuppressFinalize(this);
    }

    /// <summary>A client that sends this access token as <c>Authorization: Bearer</c>.</summary>
    public HttpClient CreateBearerClient(string accessToken)
    {
        var client = CreateClient(null);
        client.DefaultRequestHeaders.Authorization = new("Bearer", accessToken);

        return client;
    }

    /// <summary>A client signed in as development user <paramref name="user" />, or not signed in when null.</summary>
    public HttpClient CreateClient(string? user)
    {
        var client = CreateClient();
        client.Timeout = TimeSpan.FromSeconds(30);

        if (user is not null)
            client.DefaultRequestHeaders.Authorization = new("Dev", user);

        return client;
    }
}
