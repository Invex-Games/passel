using System.Net;
using System.Text.Json;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

public sealed class MeTests(ApiFixture fixture)
{
    [Fact]
    public async Task Me_matches_the_fixture_and_names_the_development_user()
    {
        var user = Users.New();
        using var client = fixture.Api.CreateClient(user);

        using var response = await client.GetAsync("/api/me", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);

        var body = await response.ReadJson();
        Fixtures.AssertMatches("me.json", body, except: ["name"]);
        Assert.Equal(user, body.GetProperty("name").GetString());
    }

    [Fact]
    public async Task The_same_name_is_the_same_user_and_another_name_is_another()
    {
        var user = Users.New();
        var ct = TestContext.Current.CancellationToken;
        using var first = fixture.Api.CreateClient(user);
        using var second = fixture.Api.CreateClient(user);
        using var other = fixture.Api.CreateClient(Users.New());

        // The first requests race to create the user; there must still be only one
        var ids = await Task.WhenAll(Enumerable.Range(0, 8)
            .Select(async i => (await (await (i % 2 == 0 ? first : second).GetAsync("/api/me", ct)).ReadJson())
                .GetProperty("id")
                .GetString()));

        Assert.Single(ids.Distinct());

        var otherId = (await (await other.GetAsync("/api/me", ct)).ReadJson()).GetProperty("id").GetString();
        Assert.NotEqual(ids[0], otherId);
    }

    [Fact]
    public async Task Names_are_case_sensitive()
    {
        var ct = TestContext.Current.CancellationToken;
        var user = Users.New();
        using var lower = fixture.Api.CreateClient(user.ToLowerInvariant());
        using var upper = fixture.Api.CreateClient(user.ToUpperInvariant());

        var lowerMe = await (await lower.GetAsync("/api/me", ct)).ReadJson();
        var upperMe = await (await upper.GetAsync("/api/me", ct)).ReadJson();

        Assert.NotEqual(lowerMe.GetProperty("id").GetString(), upperMe.GetProperty("id").GetString());
    }

    [Theory]
    [InlineData(null)]
    [InlineData("Bearer abc")]
    [InlineData("Dev")]
    [InlineData("Dev ")]
    [InlineData("Dev has two spaces")]
    [InlineData("Dev user bad/device")]
    [InlineData("Dev bad/char")]
    [InlineData("Dev 12345678901234567890123456789012345678901234567890123456789012345")]
    public async Task Missing_or_bad_credentials_get_401(string? authorization)
    {
        using var client = fixture.Api.CreateClient(null);
        using var request = new HttpRequestMessage(HttpMethod.Get, "/api/me");

        if (authorization is not null)
            request.Headers.TryAddWithoutValidation("Authorization", authorization);

        using var response = await client.SendAsync(request, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    [Theory]
    [InlineData("Dev a")]
    [InlineData("dev A.b_c-9")]
    [InlineData("DEV 1234567890123456789012345678901234567890123456789012345678901234")]
    public async Task Good_names_are_accepted(string authorization)
    {
        using var client = fixture.Api.CreateClient(null);
        using var request = new HttpRequestMessage(HttpMethod.Get, "/api/me");
        request.Headers.TryAddWithoutValidation("Authorization", authorization);

        using var response = await client.SendAsync(request, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
    }

    [Fact]
    public async Task Outside_Development_the_development_scheme_gets_401()
    {
        await using var production = new ApiFactory(fixture.ConnectionString, "Production");
        production.StartServer();
        using var client = production.CreateClient(Users.New());

        foreach (var path in new[] { "/api/me", "/api/items", "/api/events" })
        {
            using var response = await client.GetAsync(path,
                HttpCompletionOption.ResponseHeadersRead,
                TestContext.Current.CancellationToken);

            Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        }
    }
}

internal static class Users
{
    /// <summary>A development user name no other test uses.</summary>
    public static string New() => "t-" + Guid.NewGuid().ToString("N")[..20];
}

internal static class HttpExtensions
{
    public static async Task<JsonElement> ReadJson(this HttpResponseMessage response)
    {
        var text = await response.Content.ReadAsStringAsync();

        return JsonDocument.Parse(text).RootElement.Clone();
    }
}
