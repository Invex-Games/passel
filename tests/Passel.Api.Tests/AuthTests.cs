using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Ids;
using Passel.Api.Tests.Infrastructure;
using Passel.Api.Users;

namespace Passel.Api.Tests;

/// <summary>
///     Google sign-in and Passel's own tokens (decision 0017): the exchange, Bearer on the other endpoints, rotation,
///     reuse, sign-out and expiry. Google is <see cref="FakeGoogle" />.
/// </summary>
public sealed class AuthTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task A_good_ID_token_gets_tokens_that_match_the_fixture_and_work_as_Bearer()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        using var response = await SignIn(anonymous, FakeGoogle.NewSubject());

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.True(response.Headers.CacheControl?.NoStore, "Cache-Control: no-store");

        var tokens = await response.ReadJson();
        Fixtures.AssertMatches("auth/tokens.json", tokens, except: ["accessToken", "refreshToken"]);

        using var bearer = fixture.Api.CreateBearerClient(tokens.GetProperty("accessToken").GetString()!);
        using var me = await bearer.GetAsync("/api/me", Ct);

        Assert.Equal(HttpStatusCode.OK, me.StatusCode);
        var body = await me.ReadJson();
        Fixtures.AssertMatches("me.json", body, except: ["name"]);
        Assert.Equal(tokens.GetProperty("user").GetProperty("id").GetString(), body.GetProperty("id").GetString());
        Assert.Equal("Test User", body.GetProperty("name").GetString());

        // An existing endpoint, end to end: send, then read the feed
        using var note = new StringContent(Fixtures.Text("send/note.json"), System.Text.Encoding.UTF8, "application/json");
        using var sent = await bearer.PostAsync("/api/items", note, Ct);

        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);

        var page = await (await bearer.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(1, page.GetProperty("items").GetArrayLength());
    }

    [Fact]
    public async Task The_same_subject_is_the_same_user_under_either_spelling_of_the_issuer()
    {
        var subject = FakeGoogle.NewSubject();
        using var anonymous = fixture.Api.CreateClient(null);

        var first = await (await SignIn(anonymous, subject)).ReadJson();
        var second = await (await SignIn(anonymous, subject, issuer: "accounts.google.com", name: "Renamed")).ReadJson();
        var other = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();

        Assert.Equal(UserId(first), UserId(second));
        Assert.NotEqual(UserId(first), UserId(other));

        // A new installation each time, and the name follows Google's
        Assert.NotEqual(first.GetProperty("refreshToken").GetString(), second.GetProperty("refreshToken").GetString());
        Assert.Equal("Renamed", second.GetProperty("user").GetProperty("name").GetString());
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(2)]
    public async Task Every_configured_client_id_is_an_accepted_audience(int client)
    {
        using var anonymous = fixture.Api.CreateClient(null);
        using var response = await SignIn(anonymous, FakeGoogle.NewSubject(), audience: FakeGoogle.ClientIds[client]);

        Assert.True(response.StatusCode == HttpStatusCode.OK, await response.Content.ReadAsStringAsync(Ct));
    }

    public static TheoryData<string> RefusedTokens() =>
    [
        "bad-signature",
        "wrong-audience",
        "wrong-issuer",
        "expired",
        "wrong-nonce",
        "no-nonce",
        "not-a-token",
    ];

    [Theory]
    [MemberData(nameof(RefusedTokens))]
    public async Task A_refused_ID_token_gets_401_and_creates_nothing(string kind)
    {
        const string nonce = "the-nonce-0123456789";
        var subject = FakeGoogle.NewSubject();

        var idToken = kind switch
        {
            "bad-signature" => FakeGoogle.IdToken(subject, nonce, key: FakeGoogle.ForgedKey),
            "wrong-audience" => FakeGoogle.IdToken(subject, nonce, audience: "someone-else.apps"),
            "wrong-issuer" => FakeGoogle.IdToken(subject, nonce, issuer: "https://accounts.example.com"),
            "expired" => FakeGoogle.IdToken(subject, nonce, expires: DateTime.UtcNow.AddMinutes(-5)),
            "wrong-nonce" => FakeGoogle.IdToken(subject, "another-nonce-0123456789"),
            "no-nonce" => FakeGoogle.IdToken(subject, null),
            _ => "not-a-token",
        };

        using var anonymous = fixture.Api.CreateClient(null);
        using var response = await anonymous.PostAsJsonAsync("/api/auth/google", new { idToken, nonce }, Ct);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);

        Assert.Equal(0L, await Scalar("select count(*) from passel.mt_doc_user where subject = $1", subject));
    }

    [Theory]
    [InlineData("""{ "nonce": "n0123456789" }""", "idToken")]
    [InlineData("""{ "idToken": "x.y.z" }""", "nonce")]
    [InlineData("""{ "idToken": " ", "nonce": "" }""", "idToken,nonce")]
    public async Task A_sign_in_missing_a_field_gets_400(string body, string keys)
    {
        using var anonymous = fixture.Api.CreateClient(null);
        using var content = new StringContent(body, System.Text.Encoding.UTF8, "application/json");
        using var response = await anonymous.PostAsync("/api/auth/google", content, Ct);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);

        var errors = (await response.ReadJson()).GetProperty("errors");
        Assert.Equal(keys.Split(','), errors.EnumerateObject().Select(p => p.Name).Order());
    }

    [Theory]
    [InlineData("/api/auth/google")]
    [InlineData("/api/auth/refresh")]
    [InlineData("/api/auth/sign-out")]
    public async Task An_auth_body_over_16_KB_gets_413_and_one_not_JSON_gets_415(string path)
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var large = $"{{ \"idToken\": \"{new string('a', 17 * 1024)}\", \"nonce\": \"n\" }}";

        using var largeContent = new StringContent(large, System.Text.Encoding.UTF8, "application/json");
        using var tooLarge = await anonymous.PostAsync(path, largeContent, Ct);

        Assert.Equal(HttpStatusCode.RequestEntityTooLarge, tooLarge.StatusCode);

        using var formContent = new StringContent("refreshToken=x", System.Text.Encoding.UTF8,
            "application/x-www-form-urlencoded");

        using var notJson = await anonymous.PostAsync(path, formContent, Ct);

        Assert.Equal(HttpStatusCode.UnsupportedMediaType, notJson.StatusCode);
    }

    [Fact]
    public async Task A_refresh_rotates_the_refresh_token_and_gives_a_working_access_token()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var first = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();

        using var refreshed = await Refresh(anonymous, first);
        Assert.Equal(HttpStatusCode.OK, refreshed.StatusCode);
        Assert.True(refreshed.Headers.CacheControl?.NoStore, "Cache-Control: no-store");

        var second = await refreshed.ReadJson();
        Fixtures.AssertMatches("auth/tokens.json", second, except: ["accessToken", "refreshToken"]);
        Assert.Equal(UserId(first), UserId(second));
        Assert.NotEqual(first.GetProperty("refreshToken").GetString(), second.GetProperty("refreshToken").GetString());

        using var bearer = fixture.Api.CreateBearerClient(second.GetProperty("accessToken").GetString()!);
        Assert.Equal(HttpStatusCode.OK, (await bearer.GetAsync("/api/me", Ct)).StatusCode);

        // And again from the new one
        Assert.Equal(HttpStatusCode.OK, (await Refresh(anonymous, second)).StatusCode);
    }

    [Fact]
    public async Task Reusing_a_rotated_refresh_token_signs_that_installation_out_and_no_other()
    {
        var subject = FakeGoogle.NewSubject();
        using var anonymous = fixture.Api.CreateClient(null);
        var first = await (await SignIn(anonymous, subject)).ReadJson();
        var otherDevice = await (await SignIn(anonymous, subject)).ReadJson();
        var second = await (await Refresh(anonymous, first)).ReadJson();

        // The old token again, as a thief who copied it would send it
        using var reused = await Refresh(anonymous, first);
        Assert.Equal(HttpStatusCode.Unauthorized, reused.StatusCode);
        Fixtures.AssertMatches("problems/unauthorized.json", await reused.ReadJson(), except: ["detail"]);

        // The rightful holder's newer tokens are dead too, at once
        Assert.Equal(HttpStatusCode.Unauthorized, (await Refresh(anonymous, second)).StatusCode);

        using var bearer = fixture.Api.CreateBearerClient(second.GetProperty("accessToken").GetString()!);
        Assert.Equal(HttpStatusCode.Unauthorized, (await bearer.GetAsync("/api/me", Ct)).StatusCode);

        // The user's other installation is untouched
        Assert.Equal(HttpStatusCode.OK, (await Refresh(anonymous, otherDevice)).StatusCode);
    }

    [Fact]
    public async Task Sign_out_revokes_the_refresh_token_and_its_access_tokens()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var tokens = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();

        using var signedOut = await anonymous.PostAsJsonAsync("/api/auth/sign-out",
            new { refreshToken = tokens.GetProperty("refreshToken").GetString() }, Ct);

        Assert.Equal(HttpStatusCode.NoContent, signedOut.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await Refresh(anonymous, tokens)).StatusCode);

        using var bearer = fixture.Api.CreateBearerClient(tokens.GetProperty("accessToken").GetString()!);
        Assert.Equal(HttpStatusCode.Unauthorized, (await bearer.GetAsync("/api/me", Ct)).StatusCode);

        // Signing out again, or with nonsense, still answers 204
        foreach (var refreshToken in new[] { tokens.GetProperty("refreshToken").GetString(), "nonsense", null })
        {
            using var again = await anonymous.PostAsJsonAsync("/api/auth/sign-out", new { refreshToken }, Ct);
            Assert.Equal(HttpStatusCode.NoContent, again.StatusCode);
        }
    }

    [Fact]
    public async Task Signing_out_ends_the_installations_open_streams_at_once_and_no_others()
    {
        var subject = FakeGoogle.NewSubject();
        using var phone = await SignedIn.As(fixture.Api, subject);
        using var laptop = await SignedIn.As(fixture.Api, subject);

        await using var phoneStream = await EventStream.Open(phone.Client, Ct);
        await using var laptopStream = await EventStream.Open(laptop.Client, Ct);
        Assert.Equal("resync", (await phoneStream.Next()).Name);
        Assert.Equal("resync", (await laptopStream.Next()).Name);

        using var anonymous = fixture.Api.CreateClient(null);
        using var signedOut = await anonymous.PostAsJsonAsync("/api/auth/sign-out",
            new { refreshToken = laptop.RefreshToken }, Ct);
        Assert.Equal(HttpStatusCode.NoContent, signedOut.StatusCode);

        // At once, not when the access token expires
        await laptopStream.AssertEnds(TimeSpan.FromSeconds(10));

        // The phone's stream stays open and still hears its account's changes
        using var sent = await phone.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "still here" }, Ct);
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
        Assert.Equal("item-created", (await phoneStream.Next()).Name);
    }

    [Fact]
    public async Task Reusing_a_rotated_refresh_token_ends_the_installations_open_streams_at_once()
    {
        var subject = FakeGoogle.NewSubject();
        using var phone = await SignedIn.As(fixture.Api, subject);
        using var other = await SignedIn.As(fixture.Api, subject);
        using var anonymous = fixture.Api.CreateClient(null);

        // The rightful holder refreshes and opens a stream with its new access token
        using var refreshed = await anonymous.PostAsJsonAsync("/api/auth/refresh",
            new { refreshToken = phone.RefreshToken }, Ct);
        Assert.Equal(HttpStatusCode.OK, refreshed.StatusCode);
        using var holder = fixture.Api.CreateBearerClient((await refreshed.ReadJson()).GetProperty("accessToken").GetString()!);

        await using var holderStream = await EventStream.Open(holder, Ct);
        await using var otherStream = await EventStream.Open(other.Client, Ct);
        Assert.Equal("resync", (await holderStream.Next()).Name);
        Assert.Equal("resync", (await otherStream.Next()).Name);

        // The old token again, as a thief who copied it would send it
        using var reused = await anonymous.PostAsJsonAsync("/api/auth/refresh",
            new { refreshToken = phone.RefreshToken }, Ct);
        Assert.Equal(HttpStatusCode.Unauthorized, reused.StatusCode);

        await holderStream.AssertEnds(TimeSpan.FromSeconds(10));

        // The user's other installation keeps its stream
        using var sent = await other.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "still here" }, Ct);
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
        Assert.Equal("item-created", (await otherStream.Next()).Name);
    }

    [Fact]
    public async Task An_access_token_names_nothing_that_can_sign_its_installation_out()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var tokens = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();

        // Anyone holding the access token can read its claims, so a refresh token made from its sid must do nothing
        var sid = new JsonWebToken(tokens.GetProperty("accessToken").GetString()).GetPayloadValue<string>("sid");
        Assert.DoesNotContain(sid, tokens.GetProperty("refreshToken").GetString()!);
        var made = $"{sid}.{new string('A', 43)}";

        using var refreshed = await anonymous.PostAsJsonAsync("/api/auth/refresh", new { refreshToken = made }, Ct);
        Assert.Equal(HttpStatusCode.Unauthorized, refreshed.StatusCode);

        using var signedOut = await anonymous.PostAsJsonAsync("/api/auth/sign-out", new { refreshToken = made }, Ct);
        Assert.Equal(HttpStatusCode.NoContent, signedOut.StatusCode);

        using var bearer = fixture.Api.CreateBearerClient(tokens.GetProperty("accessToken").GetString()!);
        Assert.Equal(HttpStatusCode.OK, (await bearer.GetAsync("/api/me", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await Refresh(anonymous, tokens)).StatusCode);
    }

    [Theory]
    [InlineData("nonsense")]
    [InlineData("00000000000000000000000000000000.EXAMPLE-refresh-token-NOT-REAL-000000000000")]
    public async Task An_unknown_refresh_token_gets_401(string refreshToken)
    {
        using var anonymous = fixture.Api.CreateClient(null);
        using var response = await anonymous.PostAsJsonAsync("/api/auth/refresh", new { refreshToken }, Ct);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    [Fact]
    public async Task A_refresh_token_unused_past_its_lifetime_gets_401()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var tokens = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();
        var installation = tokens.GetProperty("refreshToken").GetString()![..32];

        await Scalar("update passel.installation set expires_at = now() - interval '1 second' where id = $1::uuid",
            installation);

        Assert.Equal(HttpStatusCode.Unauthorized, (await Refresh(anonymous, tokens)).StatusCode);
        Assert.Equal(0L, await Scalar("select count(*) from passel.installation where id = $1::uuid", installation));
    }

    [Fact]
    public async Task A_refresh_extends_the_installation_by_the_refresh_lifetime()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var tokens = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();
        var installation = tokens.GetProperty("refreshToken").GetString()![..32];

        await Scalar("update passel.installation set expires_at = now() + interval '1 day' where id = $1::uuid",
            installation);

        Assert.Equal(HttpStatusCode.OK, (await Refresh(anonymous, tokens)).StatusCode);

        // About 90 days from now. The API's clock and the database's may differ a little, so not to the second
        var days = await Scalar(
            "select extract(epoch from expires_at - now()) / 86400 from passel.installation where id = $1::uuid",
            installation);

        Assert.InRange(Convert.ToDouble(days), 89.9, 90.1);
    }

    [Theory]
    [InlineData("forged")]
    [InlineData("expired")]
    [InlineData("other-audience")]
    [InlineData("garbage")]
    public async Task A_bad_access_token_gets_401_with_a_Bearer_challenge(string kind)
    {
        var services = fixture.Api.Services;
        // A real user, since an installation needs one
        var userId = (await services.GetRequiredService<UserAccounts>().FindOrCreateDevUser($"bad-token-{kind}", Ct)).Id;
        var (sessionId, _) = (await services.GetRequiredService<Installations>().Create(userId, Ct))!.Value;
        var publicId = services.GetRequiredService<PublicIds>().Encode(userId);

        var key = kind == "forged" ? AccessTokens.RandomKey() : services.GetRequiredService<AccessTokens>().Key;
        var now = DateTime.UtcNow;

        var token = kind == "garbage"
            ? "garbage"
            : new JsonWebTokenHandler { SetDefaultTimesOnTokenCreation = false }.CreateToken(new SecurityTokenDescriptor
            {
                Issuer = AccessTokens.Issuer,
                Audience = kind == "other-audience" ? "someone-else" : AccessTokens.Audience,
                Claims = new Dictionary<string, object> { ["sub"] = publicId, ["sid"] = sessionId.ToString("N") },
                IssuedAt = now.AddHours(-1),
                NotBefore = now.AddHours(-1),
                Expires = kind == "expired" ? now.AddSeconds(-1) : now.AddMinutes(10),
                SigningCredentials = new(key, AccessTokens.Algorithm),
            });

        using var bearer = fixture.Api.CreateBearerClient(token);
        using var response = await bearer.GetAsync("/api/me", Ct);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        Assert.Equal("Bearer", response.Headers.WwwAuthenticate.Single().Scheme);
    }

    [Fact]
    public async Task An_event_stream_ends_when_its_access_token_expires()
    {
        await using var api = new ApiFactory(fixture.ConnectionString, "Development",
            settings: new Dictionary<string, string> { ["Auth:AccessTokenLifetime"] = "00:00:03" });

        api.StartServer();

        using var anonymous = api.CreateClient(null);
        var tokens = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();
        Assert.Equal(3, tokens.GetProperty("expiresIn").GetInt32());

        using var bearer = api.CreateBearerClient(tokens.GetProperty("accessToken").GetString()!);
        await using var stream = await EventStream.Open(bearer, Ct);

        Assert.Equal("resync", (await stream.Next()).Name);
        await stream.AssertEnds(TimeSpan.FromSeconds(10));

        // And the token no longer opens one
        using var again = await bearer.GetAsync("/api/events", HttpCompletionOption.ResponseHeadersRead, Ct);
        Assert.Equal(HttpStatusCode.Unauthorized, again.StatusCode);
    }

    [Fact]
    public async Task Outside_Development_Bearer_works_and_Dev_is_refused()
    {
        await using var production = new ApiFactory(fixture.ConnectionString, "Production");
        production.StartServer();

        // Production can't reach the fake Google over http, so the tokens are made as a sign-in would make them
        var services = production.Services;
        var user = await services.GetRequiredService<Passel.Api.Users.UserAccounts>()
            .FindOrCreateSignedInUser(new(FakeGoogle.Issuer, FakeGoogle.NewSubject(), "Prod User"), Ct) ??
                   throw new InvalidOperationException("The signup cap refused the user");

        var (sessionId, _) = (await services.GetRequiredService<Installations>().Create(user.Id, Ct))!.Value;
        var accessToken = services.GetRequiredService<AccessTokens>()
            .Issue(services.GetRequiredService<PublicIds>().Encode(user.Id), sessionId);

        using var bearer = production.CreateBearerClient(accessToken);
        Assert.Equal(HttpStatusCode.OK, (await bearer.GetAsync("/api/me", Ct)).StatusCode);

        foreach (var credentials in new[] { Users.New(), $"{Users.New()} android" })
        {
            using var dev = production.CreateClient(credentials);
            using var refused = await dev.GetAsync("/api/me", Ct);
            Assert.Equal(HttpStatusCode.Unauthorized, refused.StatusCode);
            Assert.Equal("Bearer", refused.Headers.WwwAuthenticate.Single().Scheme);
        }
    }

    [Theory]
    [InlineData("", "Auth:SigningKey is not set")]
    [InlineData("c2hvcnQ=", "shorter than 32 bytes")]
    public async Task Outside_Development_the_API_refuses_to_start_without_a_good_signing_key(string key, string error)
    {
        await using var production = new ApiFactory(fixture.ConnectionString, "Production",
            settings: new Dictionary<string, string> { ["Auth:SigningKey"] = key });

        var thrown = Assert.ThrowsAny<Exception>(() => production.StartServer());

        Assert.Contains(error, AllMessages(thrown));
    }

    private static string AllMessages(Exception? ex)
    {
        var messages = new List<string>();

        for (; ex is not null; ex = ex.InnerException)
            messages.Add(ex.Message);

        return string.Join(" | ", messages);
    }

    private static string? UserId(JsonElement tokens) => tokens.GetProperty("user").GetProperty("id").GetString();

    private static Task<HttpResponseMessage> SignIn(HttpClient client, string subject, string? audience = null,
        string issuer = FakeGoogle.Issuer, string? name = "Test User")
    {
        var nonce = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));
        var idToken = FakeGoogle.IdToken(subject, nonce, audience, issuer, name: name);

        return client.PostAsJsonAsync("/api/auth/google", new { idToken, nonce }, Ct);
    }

    private static Task<HttpResponseMessage> Refresh(HttpClient client, JsonElement tokens) =>
        client.PostAsJsonAsync("/api/auth/refresh", new { refreshToken = tokens.GetProperty("refreshToken").GetString() },
            Ct);

    private async Task<object?> Scalar(string sql, params object[] values)
    {
        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);
        await using var command = new NpgsqlCommand(sql, connection);

        foreach (var value in values)
            command.Parameters.Add(new() { Value = value });

        return await command.ExecuteScalarAsync(Ct);
    }
}
