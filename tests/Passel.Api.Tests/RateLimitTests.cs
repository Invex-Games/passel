using System.Net;
using System.Text;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Options;
using Passel.Api.Limits;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     The rate limits: sends per user (decision 0017), and Google sign-in and refresh per client address, with the
///     address taken from <c>X-Forwarded-For</c> only when it is trusted, and then only its last hop.
/// </summary>
public sealed class RateLimitTests(ApiFixture fixture)
{
    private const string RefreshPath = "/api/auth/refresh";
    private const string SignInPath = "/api/auth/google";

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task The_61st_send_in_a_minute_answers_429_with_Retry_After_and_other_users_still_send()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, new() { ["RateLimits:SendsPerMinute"] = "60" });
        using var user = api.CreateClient(Users.New());
        using var other = api.CreateClient(Users.New());

        // A refused send counts too: its place was taken before the body was read
        using (var invalid = await Send(user, """{"kind":"note","text":""}"""))
            Assert.Equal(HttpStatusCode.BadRequest, invalid.StatusCode);

        for (var i = 1; i < 60; i++)
        {
            using var sent = await Send(user, Fixtures.Text("send/note.json"));
            Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
        }

        using (var refused = await Send(user, Fixtures.Text("send/note.json")))
        {
            Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
            Assert.Equal("application/problem+json", refused.Content.Headers.ContentType?.MediaType);
            Assert.InRange(RetryAfter(refused), 1, 60);
            Fixtures.AssertMatches("problems/too-many-requests.json", await refused.ReadJson());
        }

        // Nothing was stored for the refused send, and reading isn't limited
        using (var feed = await user.GetAsync("/api/items?limit=100", Ct))
        {
            Assert.Equal(HttpStatusCode.OK, feed.StatusCode);
            Assert.Equal(59, (await feed.ReadJson()).GetProperty("items").GetArrayLength());
        }

        // Another user has a minute of their own
        using (var sent = await Send(other, Fixtures.Text("send/note.json")))
            Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
    }

    [Fact]
    public void Sends_are_counted_over_any_60_seconds_and_a_refused_one_isn_t_counted()
    {
        var time = new ManualTime();
        var limiter = new SendLimiter(Options.Create(new RateLimitOptions { SendsPerMinute = 3 }), time);
        var user = Guid.NewGuid();
        var other = Guid.NewGuid();

        Assert.True(limiter.TryAcquire(user, out _));
        time.Advance(TimeSpan.FromSeconds(20));
        Assert.True(limiter.TryAcquire(user, out _));
        time.Advance(TimeSpan.FromSeconds(20));
        Assert.True(limiter.TryAcquire(user, out _));

        // At 40 seconds: the first send leaves the window at 60
        Assert.False(limiter.TryAcquire(user, out var retryAfter));
        Assert.Equal(TimeSpan.FromSeconds(20), retryAfter);
        Assert.True(limiter.TryAcquire(other, out _));

        // A fixed window would start afresh at 60 seconds and let three more through; this lets one through
        time.Advance(TimeSpan.FromSeconds(19));
        Assert.False(limiter.TryAcquire(user, out retryAfter));
        Assert.Equal(TimeSpan.FromSeconds(1), retryAfter);
        time.Advance(TimeSpan.FromSeconds(1));
        Assert.True(limiter.TryAcquire(user, out _));
        Assert.False(limiter.TryAcquire(user, out retryAfter));
        Assert.Equal(TimeSpan.FromSeconds(20), retryAfter);
    }

    [Fact]
    public async Task Overlapping_sends_are_logged_in_time_order()
    {
        var start = new DateTimeOffset(2026, 12, 21, 12, 0, 0, TimeSpan.Zero);
        var time = new ScriptedTime(start);
        var limiter = new SendLimiter(Options.Create(new RateLimitOptions { SendsPerMinute = 2 }), time);
        var user = Guid.NewGuid();
        Task<bool>? overlapping = null;

        // The first send reads the clock, then another send of the user's reads a later time before the first is
        // logged. Read outside the lock, the later one would be logged first
        time.Next = () =>
        {
            time.Next = () => start + TimeSpan.FromSeconds(10);
            overlapping = Task.Run(() => limiter.TryAcquire(user, out _));
            overlapping.Wait(TimeSpan.FromMilliseconds(200));

            return start;
        };

        Assert.True(limiter.TryAcquire(user, out _));
        Assert.True(await overlapping!);

        // At 60.5 seconds the first has left the window and the one at 10 seconds hasn't, so there is room for one.
        // Out of order, the sweep would take the log's tail for its newest send, drop the log and let two through
        time.Next = () => start + TimeSpan.FromSeconds(60.5);
        Assert.True(limiter.TryAcquire(user, out _));
        Assert.False(limiter.TryAcquire(user, out var retryAfter));
        Assert.Equal(TimeSpan.FromSeconds(9.5), retryAfter);
    }

    [Fact]
    public void A_user_who_stopped_sending_is_forgotten()
    {
        var time = new ManualTime();
        var limiter = new SendLimiter(Options.Create(new RateLimitOptions { SendsPerMinute = 3 }), time);

        Assert.True(limiter.TryAcquire(Guid.NewGuid(), out _));
        Assert.True(limiter.TryAcquire(Guid.NewGuid(), out _));
        Assert.Equal(2, limiter.Tracked);

        time.Advance(TimeSpan.FromMinutes(1));
        Assert.True(limiter.TryAcquire(Guid.NewGuid(), out _));
        Assert.Equal(1, limiter.Tracked);
    }

    [Fact]
    public async Task Sign_in_and_refresh_are_limited_per_address_each_on_its_own()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, new()
        {
            ["RateLimits:SignInsPerAddressPerMinute"] = "2",
            ["RateLimits:RefreshesPerAddressPerMinute"] = "3",
            ["ClientAddress:TrustForwardedFor"] = "true",
        });

        using var client = api.CreateClient(null);
        const string address = "198.51.100.1";

        // Failed refreshes count: the token is only an example, which the API refuses
        for (var i = 0; i < 3; i++)
            Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, RefreshPath, address));

        using (var refused = await Post(client, RefreshPath, address))
        {
            Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
            Assert.Equal("application/problem+json", refused.Content.Headers.ContentType?.MediaType);
            Assert.True(refused.Headers.CacheControl?.NoStore, "Cache-Control: no-store");
            Assert.InRange(RetryAfter(refused), 1, 60);
            Fixtures.AssertMatches("problems/too-many-requests.json", await refused.ReadJson(), except: ["detail"]);
        }

        // Sign-in has its own allowance, which runs out on its own
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, SignInPath, address));
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, SignInPath, address));
        Assert.Equal(HttpStatusCode.TooManyRequests, await Status(client, SignInPath, address));

        // Another address has its own, and sign-out isn't limited
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, RefreshPath, "198.51.100.2"));
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, SignInPath, "198.51.100.2"));
        Assert.Equal(HttpStatusCode.NoContent, await Status(client, "/api/auth/sign-out", address));
    }

    [Fact]
    public async Task Only_the_last_forwarded_hop_counts_so_a_client_can_t_pick_its_address()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, new()
        {
            ["RateLimits:RefreshesPerAddressPerMinute"] = "1",
            ["ClientAddress:TrustForwardedFor"] = "true",
        });

        using var client = api.CreateClient(null);

        // Caddy appends the address it saw to whatever the client sent: only that last hop is the client's
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, RefreshPath, "203.0.113.5, 198.51.100.1"));
        Assert.Equal(HttpStatusCode.TooManyRequests, await Status(client, RefreshPath, "203.0.113.6, 198.51.100.1"));
        Assert.Equal(HttpStatusCode.TooManyRequests, await Status(client, RefreshPath, "198.51.100.1"));

        // An IPv6 address counts as its /64
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, RefreshPath, "2001:db8:1:2::1"));
        Assert.Equal(HttpStatusCode.TooManyRequests, await Status(client, RefreshPath, "2001:db8:1:2:ffff::9"));
    }

    [Fact]
    public async Task X_Forwarded_For_is_ignored_unless_it_is_trusted()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, new() { ["RateLimits:RefreshesPerAddressPerMinute"] = "1" });
        using var client = api.CreateClient(null);

        // Both come from 127.0.0.1, whatever the header says
        Assert.Equal(HttpStatusCode.Unauthorized, await Status(client, RefreshPath, "198.51.100.1"));
        Assert.Equal(HttpStatusCode.TooManyRequests, await Status(client, RefreshPath, "198.51.100.2"));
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
        var address = new ClientAddress(Options.Create(new ClientAddressOptions { TrustForwardedFor = true }));
        var context = new DefaultHttpContext();
        context.Connection.RemoteIpAddress = IPAddress.Loopback;

        foreach (var value in forwarded)
            context.Request.Headers.Append("X-Forwarded-For", value);

        Assert.Equal(key, address.Key(context));
    }

    [Fact]
    public void The_forwarded_header_is_ignored_when_it_isn_t_trusted()
    {
        var address = new ClientAddress(Options.Create(new ClientAddressOptions()));
        var context = new DefaultHttpContext();
        context.Connection.RemoteIpAddress = IPAddress.Parse("192.0.2.4");
        context.Request.Headers.Append("X-Forwarded-For", "198.51.100.7");

        Assert.Equal("192.0.2.4", address.Key(context));
    }

    private static ApiFactory Start(SchemaDatabase database, Dictionary<string, string> settings)
    {
        var api = new ApiFactory(database.Admin, "Development", null, settings);
        api.StartServer();

        return api;
    }

    private static async Task<HttpResponseMessage> Send(HttpClient client, string body) =>
        await client.PostAsync("/api/items", Json(body), Ct);

    private static async Task<HttpResponseMessage> Post(HttpClient client, string path, string forwardedFor)
    {
        var body = path == SignInPath ? Fixtures.Text("auth/google.json") : Fixtures.Text("auth/refresh.json");
        using var request = new HttpRequestMessage(HttpMethod.Post, path) { Content = Json(body) };
        request.Headers.Add("X-Forwarded-For", forwardedFor);

        return await client.SendAsync(request, Ct);
    }

    private static async Task<HttpStatusCode> Status(HttpClient client, string path, string forwardedFor)
    {
        using var response = await Post(client, path, forwardedFor);

        return response.StatusCode;
    }

    private static int RetryAfter(HttpResponseMessage response) =>
        int.Parse(Assert.Single(response.Headers.GetValues("Retry-After")));

    private static StringContent Json(string json) => new(json, Encoding.UTF8, "application/json");

    /// <summary>A clock that answers whatever the test says it should next.</summary>
    private sealed class ScriptedTime(DateTimeOffset start) : TimeProvider
    {
        public Func<DateTimeOffset> Next { get; set; } = () => start;

        public override DateTimeOffset GetUtcNow() => Next();
    }

    /// <summary>A clock the test moves by hand.</summary>
    private sealed class ManualTime : TimeProvider
    {
        private DateTimeOffset _now = new(2026, 12, 21, 12, 0, 0, TimeSpan.Zero);

        public override DateTimeOffset GetUtcNow() => _now;

        public void Advance(TimeSpan by) => _now += by;
    }
}
