using System.Diagnostics;
using System.Net;
using System.Reflection;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.Extensions.DependencyInjection;
using Passel.Api.Health;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     <c>GET /api/health</c>, which answers without credentials in every environment, and the <c>healthcheck</c>
///     command the container runs against it.
/// </summary>
public sealed class HealthTests(ApiFixture fixture)
{
    private static CancellationToken Token => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Health_answers_healthy_without_credentials_in_Development()
    {
        using var client = fixture.Api.CreateClient(null);

        await AssertHealth(client, HttpStatusCode.OK, "healthy");
    }

    [Fact]
    public async Task Health_answers_healthy_without_credentials_in_Production()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        await using var api = new ApiFactory(database.Api, "Production");
        api.StartServer();

        using var client = api.CreateClient(null);
        await AssertHealth(client, HttpStatusCode.OK, "healthy");

        // The development scheme refuses every request in Production, and that doesn't stop an anonymous endpoint
        using var signedIn = api.CreateClient(Users.New());
        await AssertHealth(signedIn, HttpStatusCode.OK, "healthy");
    }

    /// <summary>
    ///     In Development, because the API won't start without its database anywhere: the database goes away under
    ///     an API that is already running.
    /// </summary>
    [Fact]
    public async Task Health_answers_503_when_the_database_is_gone()
    {
        await using var database = await SchemaDatabase.Create(fixture);

        await using var api = new ApiFactory(database.Admin, "Development");
        api.StartServer();

        using var client = api.CreateClient(null);
        await AssertHealth(client, HttpStatusCode.OK, "healthy");

        await using (var server = new Npgsql.NpgsqlConnection(fixture.ConnectionString))
        {
            await server.OpenAsync(Token);
            await SchemaDatabase.Execute(server, $"drop database {database.Name} with (force)");
        }

        await AssertHealth(client, HttpStatusCode.ServiceUnavailable, "unhealthy");
    }

    [Theory]
    [InlineData(null, 8080)]
    [InlineData("", 8080)]
    [InlineData("5000", 5000)]
    [InlineData(" 5000 ; 5001", 5000)]
    [InlineData(";5001", 5001)]
    [InlineData("http", null)]
    [InlineData("0", null)]
    [InlineData("65536", null)]
    [InlineData("-1", null)]
    public void The_probe_uses_the_first_port(string? httpPorts, int? expected) =>
        Assert.Equal(expected, HealthCheckCommand.Port(httpPorts));

    [Fact]
    public async Task The_healthcheck_command_succeeds_against_a_healthy_api()
    {
        var port = new Uri(fixture.Api.Services.GetRequiredService<IServer>()
            .Features.Get<IServerAddressesFeature>()!
            .Addresses.First()).Port;

        // With no configuration at all: no connection string, no alphabet, and Production
        var (exitCode, output) = await RunHealthCheck($"{port};1");

        Assert.True(exitCode == 0, output);
        Assert.Equal("", output);
    }

    [Fact]
    public async Task The_healthcheck_command_fails_and_says_why_when_nothing_answers()
    {
        // Port 1 (tcpmux) is closed on any machine that runs these tests
        var (exitCode, output) = await RunHealthCheck("1");

        Assert.Equal(1, exitCode);
        Assert.StartsWith("healthcheck: http://localhost:1/api/health failed: ", output);
        Assert.Single(output.Split('\n', StringSplitOptions.RemoveEmptyEntries));
    }

    private static async Task AssertHealth(HttpClient client, HttpStatusCode status, string health)
    {
        using var response = await client.GetAsync("/api/health", Token);

        Assert.Equal(status, response.StatusCode);
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);
        Assert.Equal("no-store", response.Headers.CacheControl?.ToString());

        var body = await response.ReadJson();
        Assert.Equal(health, body.GetProperty("status").GetString());

        var version = body.GetProperty("version").GetString();
        Assert.False(string.IsNullOrEmpty(version));
        Assert.DoesNotContain('+', version);
        Assert.Equal(HealthEndpoints.Version, version);
    }

    /// <summary>Runs <c>Passel.Api.dll healthcheck</c> as the container does, and returns its exit code and output.</summary>
    private static async Task<(int ExitCode, string Output)> RunHealthCheck(string httpPorts)
    {
        var directory = typeof(HealthTests).Assembly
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
        start.ArgumentList.Add(HealthCheckCommand.Name);

        start.Environment["DOTNET_ENVIRONMENT"] = "Production";
        start.Environment["ASPNETCORE_ENVIRONMENT"] = "Production";
        start.Environment["ASPNETCORE_HTTP_PORTS"] = httpPorts;
        start.Environment.Remove("ConnectionStrings__passel");
        start.Environment.Remove("Ids__Alphabet");

        using var process = Process.Start(start)!;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));

        var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
        var error = process.StandardError.ReadToEndAsync(timeout.Token);

        try
        {
            await process.WaitForExitAsync(timeout.Token);
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);

            throw new TimeoutException("healthcheck didn't finish within 30 seconds");
        }

        return (process.ExitCode, await output + await error);
    }
}
