using System.Net;
using System.Net.Http.Json;
using System.Text;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     Devices (decision 0018): the list, describing the caller's own device, its push token, and signing another
///     device out. On the shared API, which has no FCM key, so push is off but every endpoint works.
/// </summary>
public sealed class DeviceTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task The_list_has_every_signed_in_device_marks_the_callers_and_matches_the_fixture()
    {
        var subject = FakeGoogle.NewSubject();
        using var phone = await SignedIn.As(fixture.Api, subject);
        using var browser = await SignedIn.As(fixture.Api, subject);
        using var someoneElse = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());

        using var described = await phone.Client.PutAsync("/api/devices/current", Json(Fixtures.Text("devices/describe.json")), Ct);
        Assert.Equal(HttpStatusCode.OK, described.StatusCode);
        Fixtures.AssertMatches("devices/device.json", await described.ReadJson());

        Assert.Equal(HttpStatusCode.OK, (await browser.Client.PutAsync("/api/devices/current",
            Json("""{ "name": "Chrome on Windows", "kind": "web" }"""), Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await phone.Client.PutAsync("/api/devices/current/push",
            Json(Fixtures.Text("devices/push-token.json").Replace("NOT-REAL", PushToken())), Ct)).StatusCode);

        // Both signed in this second: the newer, the browser, comes first
        using var list = await phone.Client.GetAsync("/api/devices", Ct);
        Assert.Equal(HttpStatusCode.OK, list.StatusCode);
        var body = await list.ReadJson();
        Fixtures.AssertMatches("devices/list.json", body);

        // The browser sees the same two, with itself as current, and someone else none of them
        var fromBrowser = (await (await browser.Client.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices");
        Assert.True(fromBrowser[0].GetProperty("current").GetBoolean());
        Assert.False(fromBrowser[1].GetProperty("current").GetBoolean());

        var theirs = (await (await someoneElse.Client.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices");
        Assert.Equal(1, theirs.GetArrayLength());
        Assert.NotEqual(body.GetProperty("devices")[0].GetProperty("id").GetString(), theirs[0].GetProperty("id").GetString());
        Assert.Equal(JsonNull, theirs[0].GetProperty("name").ValueKind);
    }

    [Fact]
    public async Task Describing_and_setting_a_token_refuse_what_breaks_the_rules()
    {
        using var device = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());

        foreach (var (body, keys) in new (string, string[])[]
                 {
                     ("""{ "name": "", "kind": "android" }""", ["name"]),
                     ("""{ "name": "Pixel", "kind": "ios" }""", ["kind"]),
                     ($$"""{ "name": "{{new string('x', 65)}}" }""", ["name", "kind"]),
                     ("""{ "name": "Tab\u0007", "kind": "web" }""", ["name"]),
                 })
        {
            using var response = await device.Client.PutAsync("/api/devices/current", Json(body), Ct);
            Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
            Assert.Equal(keys.Order(), (await response.ReadJson()).GetProperty("errors").EnumerateObject().Select(p => p.Name).Order());
        }

        foreach (var token in new[] { "", "has space", "new\nline", new string('a', 4097) })
        {
            using var response = await device.Client.PutAsJsonAsync("/api/devices/current/push", new { token }, Ct);
            Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        }

        using var plainText = new StringContent("token", Encoding.UTF8, "text/plain");
        using var notJson = await device.Client.PutAsync("/api/devices/current/push", plainText, Ct);
        Assert.Equal(HttpStatusCode.UnsupportedMediaType, notJson.StatusCode);

        // A name is trimmed, and a token of 4,096 characters is the longest taken
        using var trimmed = await device.Client.PutAsync("/api/devices/current", Json("""{ "name": "  Pixel  ", "kind": "android" }"""), Ct);
        Assert.Equal("Pixel", (await trimmed.ReadJson()).GetProperty("name").GetString());
        Assert.Equal(HttpStatusCode.NoContent,
            (await device.Client.PutAsJsonAsync("/api/devices/current/push", new { token = new string('a', 4096) }, Ct)).StatusCode);
    }

    [Fact]
    public async Task A_token_can_be_replaced_and_cleared_and_belongs_to_one_installation_of_any_user()
    {
        using var first = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());
        using var second = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());
        var token = PushToken();

        await SetToken(first, token);
        Assert.True(await HasPush(first));

        // Replacing it keeps one
        await SetToken(first, PushToken());
        await SetToken(first, token);
        Assert.Equal(1, await TokenRows(first.UserId));

        // The same phone signed in to another account: the token moves, so the first account's items stop reaching it
        await SetToken(second, token);
        Assert.False(await HasPush(first));
        Assert.True(await HasPush(second));

        Assert.Equal(HttpStatusCode.NoContent, (await second.Client.DeleteAsync("/api/devices/current/push", Ct)).StatusCode);
        Assert.False(await HasPush(second));

        // Clearing again is fine
        Assert.Equal(HttpStatusCode.NoContent, (await second.Client.DeleteAsync("/api/devices/current/push", Ct)).StatusCode);
    }

    [Fact]
    public async Task An_installation_that_is_gone_takes_no_token_from_another()
    {
        using var phone = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());
        var token = PushToken();
        await SetToken(phone, token);

        // As a caller signed out between its sign-in check and setting the token: nothing is set, and the device
        // that has the token keeps it
        var tokens = fixture.Api.Services.GetRequiredService<Passel.Api.Devices.PushTokens>();
        Assert.False(await tokens.Set(Guid.NewGuid(), Guid.NewGuid(), token, Ct));
        Assert.True(await HasPush(phone));
    }

    [Fact]
    public async Task Signing_another_device_out_revokes_its_tokens_and_push_token_and_ends_its_stream()
    {
        var subject = FakeGoogle.NewSubject();
        using var phone = await SignedIn.As(fixture.Api, subject);
        using var laptop = await SignedIn.As(fixture.Api, subject);
        await SetToken(laptop, PushToken());

        await using var stream = await EventStream.Open(laptop.Client, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);

        var laptopId = await CurrentId(laptop);
        using var signedOut = await phone.Client.DeleteAsync($"/api/devices/{laptopId}", Ct);
        Assert.Equal(HttpStatusCode.NoContent, signedOut.StatusCode);

        // At once, not when the access token expires
        await stream.AssertEnds(TimeSpan.FromSeconds(10));

        Assert.Equal(HttpStatusCode.Unauthorized, (await laptop.Client.GetAsync("/api/me", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await laptop.Client.GetAsync("/api/events", HttpCompletionOption.ResponseHeadersRead, Ct)).StatusCode);

        using var anonymous = fixture.Api.CreateClient(null);
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await anonymous.PostAsJsonAsync("/api/auth/refresh", new { refreshToken = laptop.RefreshToken }, Ct)).StatusCode);

        Assert.Equal(0, await TokenRows(laptop.UserId));

        var left = (await (await phone.Client.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices");
        Assert.Equal(1, left.GetArrayLength());
        Assert.True(left[0].GetProperty("current").GetBoolean());

        // The phone still works, and signing the laptop out again finds nothing
        Assert.Equal(HttpStatusCode.OK, (await phone.Client.GetAsync("/api/me", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await phone.Client.DeleteAsync($"/api/devices/{laptopId}", Ct)).StatusCode);
    }

    [Fact]
    public async Task Another_users_device_or_a_malformed_id_is_not_found()
    {
        using var mine = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());
        using var theirs = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());
        var theirId = await CurrentId(theirs);

        Assert.Equal(HttpStatusCode.NotFound, (await mine.Client.DeleteAsync($"/api/devices/{theirId}", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await mine.Client.DeleteAsync("/api/devices/not-an-id", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await mine.Client.DeleteAsync("/api/devices/current", Ct)).StatusCode);

        Assert.Equal(HttpStatusCode.OK, (await theirs.Client.GetAsync("/api/me", Ct)).StatusCode);
    }

    [Fact]
    public async Task A_device_can_sign_itself_out_by_its_id()
    {
        using var device = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());

        Assert.Equal(HttpStatusCode.NoContent,
            (await device.Client.DeleteAsync($"/api/devices/{await CurrentId(device)}", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await device.Client.GetAsync("/api/me", Ct)).StatusCode);
    }

    [Fact]
    public async Task Deleting_the_account_deletes_its_push_tokens()
    {
        var subject = FakeGoogle.NewSubject();
        using var phone = await SignedIn.As(fixture.Api, subject);
        using var tablet = await SignedIn.As(fixture.Api, subject);
        await SetToken(phone, PushToken());
        await SetToken(tablet, PushToken());
        Assert.Equal(2, await TokenRows(phone.UserId));

        using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me")
        {
            Content = JsonContent.Create(new { userId = phone.UserId }),
        };

        Assert.Equal(HttpStatusCode.NoContent, (await phone.Client.SendAsync(request, Ct)).StatusCode);
        Assert.Equal(0, await TokenRows(phone.UserId));
    }

    [Fact]
    public async Task The_development_scheme_with_a_device_signs_in_as_that_devices_installation()
    {
        var user = Users.New();
        using var phone = fixture.Api.CreateClient($"{user} android");
        using var browser = fixture.Api.CreateClient($"{user} web");
        using var plain = fixture.Api.CreateClient(user);

        // Created on first use: it can describe itself and set a push token
        Assert.Equal(HttpStatusCode.OK,
            (await phone.PutAsync("/api/devices/current", Json(Fixtures.Text("devices/describe.json")), Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent,
            (await phone.PutAsJsonAsync("/api/devices/current/push", new { token = PushToken() }, Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await browser.GetAsync("/api/me", Ct)).StatusCode);

        // Two devices of one user; the same device is the same installation on every request
        var fromPhone = (await (await phone.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices");
        Assert.Equal(2, fromPhone.GetArrayLength());
        var phoneDevice = fromPhone.EnumerateArray().Single(d => d.GetProperty("current").GetBoolean());
        Assert.Equal("android", phoneDevice.GetProperty("kind").GetString());
        Assert.True(phoneDevice.GetProperty("push").GetBoolean());

        var phoneId = phoneDevice.GetProperty("id").GetString();
        var again = (await (await phone.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices");
        Assert.Equal(phoneId, again.EnumerateArray().Single(d => d.GetProperty("current").GetBoolean()).GetProperty("id").GetString());

        // Without a device, the same user sees them both, and neither is its own
        var fromPlain = (await (await plain.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices");
        Assert.Equal(2, fromPlain.GetArrayLength());
        Assert.All(fromPlain.EnumerateArray(), d => Assert.False(d.GetProperty("current").GetBoolean()));

        // Signed out from another device, it ends its stream; its next request starts it again, as new
        await using var stream = await EventStream.Open(phone, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);
        Assert.Equal(HttpStatusCode.NoContent, (await browser.DeleteAsync($"/api/devices/{phoneId}", Ct)).StatusCode);
        await stream.AssertEnds(TimeSpan.FromSeconds(10));

        var renewed = (await (await phone.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices")
            .EnumerateArray().Single(d => d.GetProperty("current").GetBoolean());
        Assert.Equal(JsonNull, renewed.GetProperty("kind").ValueKind);
        Assert.False(renewed.GetProperty("push").GetBoolean());
    }

    [Theory]
    [InlineData("dev android extra")]
    [InlineData("dev  android")]
    [InlineData("dev android!")]
    [InlineData("dev 0123456789012345678901234567890123456789012345678901234567890123x")]
    public async Task A_development_device_name_that_breaks_the_rules_gets_401(string credentials)
    {
        using var client = fixture.Api.CreateClient(null);
        using var request = new HttpRequestMessage(HttpMethod.Get, "/api/me");
        request.Headers.TryAddWithoutValidation("Authorization", $"Dev {credentials}");

        Assert.Equal(HttpStatusCode.Unauthorized, (await client.SendAsync(request, Ct)).StatusCode);
    }

    [Fact]
    public async Task The_development_scheme_has_no_device_of_its_own()
    {
        using var dev = fixture.Api.CreateClient(Users.New());

        var list = await (await dev.GetAsync("/api/devices", Ct)).ReadJson();
        Assert.Equal(0, list.GetProperty("devices").GetArrayLength());

        Assert.Equal(HttpStatusCode.Forbidden,
            (await dev.PutAsync("/api/devices/current", Json(Fixtures.Text("devices/describe.json")), Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden,
            (await dev.PutAsJsonAsync("/api/devices/current/push", new { token = PushToken() }, Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await dev.DeleteAsync("/api/devices/current/push", Ct)).StatusCode);

        using var anonymous = fixture.Api.CreateClient(null);
        Assert.Equal(HttpStatusCode.Unauthorized, (await anonymous.GetAsync("/api/devices", Ct)).StatusCode);
    }

    private const System.Text.Json.JsonValueKind JsonNull = System.Text.Json.JsonValueKind.Null;

    internal static string PushToken() => "fcm-" + Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(24)) + ":APA91b";

    private static StringContent Json(string body) => new(body, Encoding.UTF8, "application/json");

    private static async Task SetToken(SignedIn device, string token) =>
        Assert.Equal(HttpStatusCode.NoContent,
            (await device.Client.PutAsJsonAsync("/api/devices/current/push", new { token }, Ct)).StatusCode);

    private static async Task<System.Text.Json.JsonElement> Current(SignedIn device) =>
        (await (await device.Client.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices").EnumerateArray()
        .Single(d => d.GetProperty("current").GetBoolean());

    private static async Task<string> CurrentId(SignedIn device) => (await Current(device)).GetProperty("id").GetString()!;

    private static async Task<bool> HasPush(SignedIn device) => (await Current(device)).GetProperty("push").GetBoolean();

    /// <summary>The push tokens stored for the user with this public id, read straight from the database.</summary>
    private async Task<long> TokenRows(string publicUserId)
    {
        var userId = fixture.Api.Services.GetRequiredService<Passel.Api.Ids.PublicIds>().TryDecode(publicUserId, out var id)
            ? id
            : throw new InvalidOperationException("Not a user id");

        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);
        await using var command = new NpgsqlCommand("select count(*) from passel.push_token where user_id = $1", connection);
        command.Parameters.Add(new() { Value = userId });

        return (long)(await command.ExecuteScalarAsync(Ct))!;
    }
}
