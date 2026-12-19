using System.Net;
using Microsoft.Extensions.Logging;
using Passel.Api.Logging;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     The request log the monitoring stack's 5xx alert reads (docs/monitoring.md): one line per request, with the
///     method, the route's template and the status, and nothing decision 0010 keeps out of logs.
/// </summary>
public sealed class RequestLogTests(ApiFixture fixture)
{
    private const string QuerySecret = "q7secretquery";
    private const string PathSecret = "p7secretpath";

    private static CancellationToken Token => TestContext.Current.CancellationToken;

    [Fact]
    public async Task A_request_logs_its_route_and_status_but_not_its_query_header_or_user()
    {
        var logs = new CapturedLogs();
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = new ApiFactory(database.Admin, "Development", logs);
        api.StartServer();

        var user = Users.New();
        using var client = api.CreateClient(user);

        using (var response = await client.GetAsync($"/api/me?token={QuerySecret}&{QuerySecret}=1", Token))
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);

        using (var response = await client.GetAsync($"/api/items/{PathSecret}?q={QuerySecret}", Token))
            Assert.False(response.IsSuccessStatusCode);

        using (var response = await client.GetAsync($"/api/{PathSecret}/{PathSecret}?q={QuerySecret}", Token))
            Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);

        using (var response = await client.GetAsync("/api/health", Token))
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);

        var requests = await logs.WaitForRequests(3);

        Assert.Collection(requests,
            me => AssertRequest(me, "GET", "/api/me", 200),
            item => AssertRequest(item, "GET", "/api/items/{id}", null),
            unmatched => AssertRequest(unmatched, "GET", RequestLogging.Unmatched, 404));

        // Not the health check, which the container asks every 15 seconds
        Assert.DoesNotContain(requests, r => r.Rendered.Contains("/api/health", StringComparison.Ordinal));

        // In nothing the API logged at Information or above, of any category, Production's levels included: not the
        // query, the path as sent, the credential or the user
        Assert.Contains(logs.All, e => e.Category != RequestLogging.Category && e.Level >= LogLevel.Information);

        foreach (var entry in logs.All)
        {
            Assert.DoesNotContain(QuerySecret, entry.Rendered, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain(PathSecret, entry.Rendered, StringComparison.OrdinalIgnoreCase);

            // But for the line that creates a development user, which only Development's own sign-in can reach
            if (!entry.Rendered.StartsWith("Created development user ", StringComparison.Ordinal))
                Assert.DoesNotContain(user, entry.Rendered, StringComparison.OrdinalIgnoreCase);

            Assert.DoesNotContain("Dev " + user, entry.Rendered, StringComparison.OrdinalIgnoreCase);
        }

        Assert.All(requests, r => Assert.Equal(
            ["Aborted", "DurationMs", "Method", "Route", "StatusCode", "{OriginalFormat}"],
            r.State.Keys.Order(StringComparer.Ordinal)));
    }

    [Theory]
    [InlineData("GET", "GET")]
    [InlineData("post", "POST")]
    [InlineData("DELETE", "DELETE")]
    [InlineData("PROPFIND", "OTHER")]
    [InlineData("X-SECRET", "OTHER")]
    public void A_method_is_one_of_the_standard_ones_or_OTHER(string sent, string logged) =>
        Assert.Equal(logged, RequestLogging.Method(sent));

    private static void AssertRequest(LogEntry entry, string method, string route, int? status)
    {
        Assert.Equal(LogLevel.Information, entry.Level);
        Assert.Equal(method, entry.State["Method"]);
        Assert.Equal(route, entry.State["Route"]);
        Assert.Equal("False", entry.State["Aborted"]);

        if (status is not null)
            Assert.Equal(status.ToString(), entry.State["StatusCode"]);
    }
}
