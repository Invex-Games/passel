using System.Diagnostics;
using System.Reflection;
using Npgsql;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>
///     A database of its own on the test server, with Passel's roles made by <c>roles.sql</c>, as the deploy makes
///     them, for the tests of the migrate step and the roles. Dropped when disposed.
/// </summary>
/// <remarks>
///     Roles belong to the whole server, so every such database shares <c>passel_owner</c> and <c>passel_api</c>. The
///     connection the fixture uses must be a superuser's, which the Testcontainers one is; one in
///     <c>PASSEL_TEST_POSTGRES</c> must be too.
/// </remarks>
internal sealed class SchemaDatabase : IAsyncDisposable
{
    /// <summary>The roles' password in tests.</summary>
    private const string Password = "passel-test";

    /// <summary>Creating a role isn't safe to race, so the tests run <c>roles.sql</c> one at a time.</summary>
    private static readonly SemaphoreSlim RolesLock = new(1, 1);

    private readonly string _adminConnectionString;

    private SchemaDatabase(string adminConnectionString, string name)
    {
        _adminConnectionString = adminConnectionString;
        Name = name;
    }

    public string Name { get; }

    /// <summary>The superuser, on this database.</summary>
    public string Admin => With(null);

    /// <summary>The schema's owner, as db-migrate connects.</summary>
    public string Owner => With("passel_owner");

    /// <summary>The API's role, with data access only.</summary>
    public string Api => With("passel_api");

    public static async Task<SchemaDatabase> Create(ApiFixture fixture)
    {
        var name = $"schema_{Guid.NewGuid():N}"[..20];

        await using (var server = new NpgsqlConnection(fixture.ConnectionString))
        {
            await server.OpenAsync();
            await Execute(server, $"create database {name}");
        }

        var database = new SchemaDatabase(fixture.ConnectionString, name);

        await RolesLock.WaitAsync();

        try
        {
            await using var connection = new NpgsqlConnection(database.Admin);
            await connection.OpenAsync();

            await Execute(connection, await File.ReadAllTextAsync(Path.Combine(AppContext.BaseDirectory, "roles.sql")));
            await Execute(connection, $"alter role passel_owner password '{Password}'");
            await Execute(connection, $"alter role passel_api password '{Password}'");
        }
        finally
        {
            RolesLock.Release();
        }

        return database;
    }

    /// <summary>
    ///     Runs the API's <c>db-migrate</c> command in a process of its own, as the deploy runs it, connected as
    ///     <paramref name="connectionString" />, and returns its exit code and output.
    /// </summary>
    public static async Task<(int ExitCode, string Output)> RunMigrate(string connectionString,
        params (string Name, string Value)[] settings)
    {
        var directory = typeof(SchemaDatabase).Assembly
            .GetCustomAttributes<AssemblyMetadataAttribute>()
            .Single(a => a.Key == "PasselApiDirectory")
            .Value!;

        var start = new ProcessStartInfo(Environment.GetEnvironmentVariable("DOTNET_HOST_PATH") ?? "dotnet")
        {
            WorkingDirectory = directory,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };

        start.ArgumentList.Add(Path.Combine(directory, "Passel.Api.dll"));
        start.ArgumentList.Add("db-migrate");

        start.Environment["DOTNET_ENVIRONMENT"] = "Production";
        start.Environment["ASPNETCORE_ENVIRONMENT"] = "Production";
        start.Environment["ConnectionStrings__passel"] = connectionString;

        foreach (var (name, value) in settings)
            start.Environment[name] = value;

        using var process = Process.Start(start)!;
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(2));

        var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
        var error = process.StandardError.ReadToEndAsync(timeout.Token);

        try
        {
            await process.WaitForExitAsync(timeout.Token);
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);

            throw new TimeoutException("db-migrate didn't finish within 2 minutes");
        }

        return (process.ExitCode, await output + await error);
    }

    public static async Task Execute(NpgsqlConnection connection, string sql)
    {
        await using var command = new NpgsqlCommand(sql, connection);
        await command.ExecuteNonQueryAsync();
    }

    public async Task Execute(string connectionString, string sql)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await Execute(connection, sql);
    }

    public async Task<List<string>> Query(string connectionString, string sql)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        await using var reader = await command.ExecuteReaderAsync();

        List<string> rows = [];

        while (await reader.ReadAsync())
            rows.Add(reader.GetString(0));

        return rows;
    }

    public async ValueTask DisposeAsync()
    {
        foreach (var connectionString in new[] { Admin, Owner, Api })
        {
            await using var connection = new NpgsqlConnection(connectionString);
            NpgsqlConnection.ClearPool(connection);
        }

        await using var server = new NpgsqlConnection(_adminConnectionString);
        await server.OpenAsync();
        await Execute(server, $"drop database if exists {Name} with (force)");
    }

    private string With(string? user)
    {
        var builder = new NpgsqlConnectionStringBuilder(_adminConnectionString) { Database = Name };

        if (user is not null)
        {
            builder.Username = user;
            builder.Password = Password;
        }

        return builder.ConnectionString;
    }
}
