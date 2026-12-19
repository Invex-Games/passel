using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Logging.Console;
using Microsoft.Extensions.Options;
using Passel.Api.ClientErrors;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     <c>POST /api/client-errors</c> (decision 0011): what it accepts, what it refuses, its limits, and that its log line
///     holds the report and nothing decision 0010 keeps out of logs.
/// </summary>
public sealed class ClientErrorTests(ApiFixture fixture)
{
    private const string Path = "/api/client-errors";
    private const string ForwardedSecret = "203.0.113.77";
    private const string HeaderSecret = "h7secretheader";
    private const string FieldSecret = "f7secretfield";

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    /// <summary>Limits no test reaches but the rate limit's, and the client's address taken from X-Forwarded-For.</summary>
    private static readonly Dictionary<string, string> Unlimited = new()
    {
        ["ClientErrors:PerAddressPerMinute"] = "1000",
        ["ClientErrors:PerMinute"] = "1000",
        ["ClientErrors:TrustForwardedFor"] = "true",
    };

    [Theory]
    [InlineData("client-errors/web.json")]
    [InlineData("client-errors/extension.json")]
    [InlineData("client-errors/android.json")]
    public async Task A_report_answers_204_and_is_logged_at_Error_with_only_its_fields(string fixtureName)
    {
        var logs = new CapturedLogs();
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, logs, Unlimited);
        using var client = api.CreateClient(null);

        using var response = await client.PostAsync(Path, Json(Fixtures.Text(fixtureName)), Ct);

        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
        Assert.Empty(await response.Content.ReadAsByteArrayAsync(Ct));

        var report = Fixtures.Json(fixtureName);
        var entry = Assert.Single(await logs.WaitFor(ClientErrorEndpoints.Category, 1));

        Assert.Equal(LogLevel.Error, entry.Level);
        Assert.Equal(["AppVersion", "Client", "ErrorMessage", "Stack", "{OriginalFormat}"],
            entry.State.Keys.Order(StringComparer.Ordinal));
        Assert.Equal(report.GetProperty("client").GetString(), entry.State["Client"]);
        Assert.Equal(report.GetProperty("appVersion").GetString(), entry.State["AppVersion"]);
        Assert.Equal(report.GetProperty("message").GetString(), entry.State["ErrorMessage"]);
        Assert.Equal(report.GetProperty("stack").GetString() ?? "", entry.State["Stack"]);
        Assert.StartsWith($"Client error in {entry.State["Client"]} {entry.State["AppVersion"]}\n", entry.Rendered);
    }

    [Fact]
    public async Task A_report_needs_no_credentials_and_ignores_a_bad_one()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, null, Unlimited);
        using var anonymous = api.CreateClient(null);
        using var signedIn = api.CreateClient(Users.New());

        using (var response = await anonymous.PostAsync(Path, Json(Fixtures.Text("client-errors/web.json")), Ct))
            Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);

        using (var response = await signedIn.PostAsync(Path, Json(Fixtures.Text("client-errors/web.json")), Ct))
            Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
    }

    [Fact]
    public async Task Every_rejected_report_in_the_fixture_gets_its_status_and_none_is_logged()
    {
        var logs = new CapturedLogs();
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, logs, Unlimited);
        using var client = api.CreateClient(null);
        var cases = Fixtures.Json("client-errors/rejected.json").GetProperty("cases");

        foreach (var c in cases.EnumerateArray())
        {
            var name = c.GetProperty("name").GetString();
            var body = c.TryGetProperty("rawBody", out var raw) ? raw.GetString()! : c.GetProperty("body").GetRawText();

            using var content = new ByteArrayContent(Encoding.UTF8.GetBytes(body));

            if (!c.TryGetProperty("contentType", out var contentType))
                content.Headers.ContentType = new("application/json");
            else if (contentType.ValueKind == JsonValueKind.String)
                content.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType.GetString()!);

            using var response = await client.PostAsync(Path, content, Ct);

            Assert.True(c.GetProperty("status").GetInt32() == (int)response.StatusCode,
                $"{name}: expected {c.GetProperty("status").GetInt32()}, got {(int)response.StatusCode}");

            Assert.True(response.Content.Headers.ContentType?.MediaType == "application/problem+json",
                $"{name}: expected a problem, got {response.Content.Headers.ContentType}");

            var problem = await response.ReadJson();
            Assert.Equal(c.GetProperty("status").GetInt32(), problem.GetProperty("status").GetInt32());

            if (c.TryGetProperty("errors", out var keys))
                Assert.Equal(keys.EnumerateArray().Select(k => k.GetString()).Order(),
                    problem.GetProperty("errors").EnumerateObject().Select(p => p.Name).Order());
        }

        await logs.WaitForRequests(cases.GetArrayLength());
        Assert.DoesNotContain(logs.All, e => e.Category == ClientErrorEndpoints.Category);
    }

    [Fact]
    public async Task Each_field_has_its_limit_and_a_report_at_every_limit_is_taken()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, null, Unlimited);
        using var client = api.CreateClient(null);

        var longest = Report(new('é', ClientErrorValidation.MaxMessageLength),
            new('é', ClientErrorValidation.MaxStackLength),
            "1." + new string('9', ClientErrorValidation.MaxAppVersionLength - 2));

        using (var response = await client.PostAsync(Path, Json(longest), Ct))
            Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);

        await AssertRefused(Report(new('x', ClientErrorValidation.MaxMessageLength + 1)), "message");
        await AssertRefused(Report("Boom", new('x', ClientErrorValidation.MaxStackLength + 1)), "stack");
        await AssertRefused(Report("Boom", appVersion: new('1', ClientErrorValidation.MaxAppVersionLength + 1)),
            "appVersion");

        async Task AssertRefused(string body, string field)
        {
            using var response = await client.PostAsync(Path, Json(body), Ct);

            Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
            Assert.Equal([field], (await response.ReadJson()).GetProperty("errors").EnumerateObject().Select(p => p.Name));
        }
    }

    [Fact]
    public async Task A_body_over_16_KB_gets_413_and_one_at_the_limit_does_not()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, null, Unlimited);
        using var client = api.CreateClient(null);

        var report = Report("Boom");
        var atLimit = report + new string(' ', ClientErrorEndpoints.MaxRequestBodyBytes - Encoding.UTF8.GetByteCount(report));

        using (var response = await client.PostAsync(Path, Json(atLimit), Ct))
            Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);

        using (var response = await client.PostAsync(Path, Json(atLimit + " "), Ct))
        {
            Assert.Equal(HttpStatusCode.RequestEntityTooLarge, response.StatusCode);
            Assert.Equal(413, (await response.ReadJson()).GetProperty("status").GetInt32());
        }

        // Chunked, with no Content-Length to refuse it by
        using var chunked = new StreamContent(new MemoryStream(Encoding.UTF8.GetBytes(atLimit + " ")));
        chunked.Headers.ContentType = new("application/json");
        using var request = new HttpRequestMessage(HttpMethod.Post, Path) { Content = chunked };
        request.Headers.TransferEncodingChunked = true;

        using (var response = await client.SendAsync(request, Ct))
            Assert.Equal(HttpStatusCode.RequestEntityTooLarge, response.StatusCode);
    }

    [Fact]
    public async Task Reports_are_limited_per_address_then_in_all_with_429_and_Retry_After()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, null, new Dictionary<string, string>
        {
            ["ClientErrors:PerAddressPerMinute"] = "3",
            ["ClientErrors:PerMinute"] = "5",
            ["ClientErrors:TrustForwardedFor"] = "true",
        });

        using var client = api.CreateClient(null);

        // One address: three, the last of them refused by validation, which counts too
        Assert.Equal(HttpStatusCode.NoContent, await Post(client, "198.51.100.1", Report("Boom")));
        Assert.Equal(HttpStatusCode.NoContent, await Post(client, "198.51.100.1", Report("Boom")));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(client, "198.51.100.1", Report("")));
        await AssertLimited(client, "198.51.100.1");

        // Another address has its own allowance, until the endpoint's runs out
        Assert.Equal(HttpStatusCode.NoContent, await Post(client, "198.51.100.2", Report("Boom")));
        Assert.Equal(HttpStatusCode.NoContent, await Post(client, "198.51.100.2", Report("Boom")));
        await AssertLimited(client, "198.51.100.3");

        // Other endpoints aren't limited
        using var health = await client.GetAsync("/api/health", Ct);
        Assert.Equal(HttpStatusCode.OK, health.StatusCode);
    }

    [Fact]
    public async Task X_Forwarded_For_is_ignored_unless_it_is_trusted()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, null, new Dictionary<string, string>
        {
            ["ClientErrors:PerAddressPerMinute"] = "1",
            ["ClientErrors:PerMinute"] = "100",
        });

        using var client = api.CreateClient(null);

        Assert.Equal(HttpStatusCode.NoContent, await Post(client, "198.51.100.1", Report("Boom")));
        await AssertLimited(client, "198.51.100.2");
    }

    [Fact]
    public async Task The_log_holds_no_address_header_credential_or_unknown_field()
    {
        var logs = new CapturedLogs();
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, logs, Unlimited);
        var user = Users.New();
        using var client = api.CreateClient(user);
        client.DefaultRequestHeaders.Add("X-Secret", HeaderSecret);
        client.DefaultRequestHeaders.UserAgent.ParseAdd($"Agent/{HeaderSecret}");
        client.DefaultRequestHeaders.Referrer = new($"https://passel.link/{HeaderSecret}");

        Assert.Equal(HttpStatusCode.NoContent, await Post(client, ForwardedSecret, Fixtures.Text("client-errors/web.json")));

        var unknown = $$"""{"client":"web","appVersion":"1.4.0","message":"Boom","{{FieldSecret}}":"{{FieldSecret}}"}""";
        Assert.Equal(HttpStatusCode.BadRequest, await Post(client, ForwardedSecret, unknown));

        await logs.WaitForRequests(2);
        Assert.Single(logs.All, e => e.Category == ClientErrorEndpoints.Category);

        foreach (var entry in logs.All)
        {
            Assert.DoesNotContain(ForwardedSecret, entry.Rendered, StringComparison.OrdinalIgnoreCase);
            // The connection's own address, but in the host's line that says where the server itself listens
            if (entry.Category != "Microsoft.Hosting.Lifetime")
                Assert.DoesNotContain("127.0.0.1", entry.Rendered, StringComparison.OrdinalIgnoreCase);

            Assert.DoesNotContain(HeaderSecret, entry.Rendered, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain(FieldSecret, entry.Rendered, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("Dev " + user, entry.Rendered, StringComparison.OrdinalIgnoreCase);
        }
    }

    [Fact]
    public void The_largest_report_is_one_JSON_line_under_Docker_s_16_KB()
    {
        // The worst case: every character one the JSON formatter escapes as \uXXXX
        var report = new ClientErrorReport("extension", new('9', ClientErrorValidation.MaxAppVersionLength),
            new('é', ClientErrorValidation.MaxMessageLength), new('\u2028', ClientErrorValidation.MaxStackLength));

        using var services = new ServiceCollection().AddLogging(logging => logging.AddJsonConsole()).BuildServiceProvider();
        var json = services.GetServices<ConsoleFormatter>().Single(f => f.Name == ConsoleFormatterNames.Json);
        var state = new ClientErrorEndpoints.ClientErrorLogState(report.Client!, report.AppVersion!, report.Message!,
            report.Stack);

        using var writer = new StringWriter();
        json.Write(new LogEntry<ClientErrorEndpoints.ClientErrorLogState>(LogLevel.Error, ClientErrorEndpoints.Category,
            new(1, "ClientError"), state, null, static (s, _) => s.ToString()), null, writer);

        var line = writer.ToString().TrimEnd('\n', '\r');

        Assert.DoesNotContain('\n', line);
        Assert.True(Encoding.UTF8.GetByteCount(line) < 16 * 1024, $"{Encoding.UTF8.GetByteCount(line)} bytes");

        var parsed = JsonDocument.Parse(line).RootElement;
        Assert.Equal("Error", parsed.GetProperty("LogLevel").GetString());
        Assert.Equal(report.Stack, parsed.GetProperty("State").GetProperty("Stack").GetString());
    }

    [Theory]
    [InlineData(new[] { "198.51.100.7" }, "198.51.100.7")]
    [InlineData(new[] { "10.0.0.1, 198.51.100.7" }, "198.51.100.7")]
    [InlineData(new[] { "10.0.0.1", " 198.51.100.7 " }, "198.51.100.7")]
    [InlineData(new[] { "2001:db8:1:2:3:4:5:6" }, "2001:db8:1:2::/64")]
    [InlineData(new[] { "::ffff:198.51.100.7" }, "198.51.100.7")]
    [InlineData(new[] { "not an address" }, "127.0.0.1")]
    [InlineData(new string[0], "127.0.0.1")]
    public void The_address_is_the_last_forwarded_hop_and_an_IPv6_one_its_64(string[] forwarded, string key)
    {
        var limiter = new ClientErrorLimiter(Options.Create(new ClientErrorOptions { TrustForwardedFor = true }));
        var context = new DefaultHttpContext();
        context.Connection.RemoteIpAddress = IPAddress.Loopback;

        foreach (var value in forwarded)
            context.Request.Headers.Append("X-Forwarded-For", value);

        Assert.Equal(key, limiter.Address(context));
    }

    private static ApiFactory Start(SchemaDatabase database, ILoggerProvider? logs,
        IReadOnlyDictionary<string, string> settings)
    {
        var api = new ApiFactory(database.Admin, "Development", logs, settings);
        api.StartServer();

        return api;
    }

    private static async Task<HttpStatusCode> Post(HttpClient client, string address, string body)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, Path) { Content = Json(body) };
        request.Headers.Add("X-Forwarded-For", address);

        using var response = await client.SendAsync(request, Ct);

        return response.StatusCode;
    }

    private static async Task AssertLimited(HttpClient client, string address)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, Path) { Content = Json(Report("Boom")) };
        request.Headers.Add("X-Forwarded-For", address);

        using var response = await client.SendAsync(request, Ct);

        Assert.Equal(HttpStatusCode.TooManyRequests, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);

        var retryAfter = Assert.Single(response.Headers.GetValues("Retry-After"));
        Assert.InRange(int.Parse(retryAfter), 1, 60);
    }

    private static string Report(string message, string? stack = null, string appVersion = "1.4.0") =>
        JsonSerializer.Serialize(new { client = "web", appVersion, message, stack });

    private static StringContent Json(string json) => new(json, Encoding.UTF8, "application/json");
}
