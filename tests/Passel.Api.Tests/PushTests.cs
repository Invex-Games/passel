using System.Net;
using System.Net.Http.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Passel.Api.Auth;
using Passel.Api.Ids;
using Passel.Api.Push;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     Push through FCM (decisions 0012 and 0018), against <see cref="FakeFcm" />: who gets a push, what it carries,
///     cleaning up tokens FCM refuses, retries, and the API without a key.
/// </summary>
public sealed class PushTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task A_send_pushes_once_to_each_other_device_with_a_token_and_never_to_its_own()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var api = PushApi(fcm, logs);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var phone = await SignedIn.As(api, subject);
        using var tablet = await SignedIn.As(api, subject);
        using var browser = await SignedIn.As(api, subject);
        using var someoneElse = await SignedIn.As(api, FakeGoogle.NewSubject());

        var tokens = new Dictionary<string, string>
        {
            ["sender"] = DeviceTests.PushToken(),
            ["phone"] = DeviceTests.PushToken(),
            ["tablet"] = DeviceTests.PushToken(),
            ["someoneElse"] = DeviceTests.PushToken(),
        };

        await SetToken(sender, tokens["sender"]);
        await SetToken(phone, tokens["phone"]);
        await SetToken(tablet, tokens["tablet"]);
        await SetToken(someoneElse, tokens["someoneElse"]);

        var phoneId = await CurrentId(phone);
        var tabletId = await CurrentId(tablet);

        const string secret = "The note's text, which never goes to Google";
        using var sent = await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = secret }, Ct);
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
        var itemId = (await sent.ReadJson()).GetProperty("id").GetString();

        var messages = await fcm.WaitFor(2);

        // Nothing more comes: not to the sender, the browser without a token, or another user
        await Task.Delay(TimeSpan.FromSeconds(1), Ct);
        messages = fcm.Messages;

        Assert.Equal(new[] { tokens["phone"], tokens["tablet"] }.Order(), messages.Select(m => m.Token).Order());

        foreach (var message in messages)
        {
            Fixtures.AssertMatches("push/item-created.json",
                System.Text.Json.JsonSerializer.SerializeToElement(message.Data), except: ["itemId", "deviceId"]);
            Assert.Equal(itemId, message.Data["itemId"]);
            Assert.Equal(message.Token == tokens["phone"] ? phoneId : tabletId, message.Data["deviceId"]);
            Assert.Matches(Fixtures.IdPattern(), message.Data["itemId"]);

            // Data only: no notification block, and nothing of the item but its id and kind
            Assert.DoesNotContain(secret, message.Body);
            Assert.DoesNotContain("\"notification\"", message.Body);
            Assert.Contains("\"priority\":\"HIGH\"", message.Body);
        }

        // One access token, kept for the second push
        Assert.Equal(1, fcm.AccessTokens);

        // A link says so
        using var link = await phone.Client.PostAsJsonAsync("/api/items", new { kind = "link", url = "https://example.com/" }, Ct);
        Assert.Equal(HttpStatusCode.Created, link.StatusCode);
        messages = await fcm.WaitFor(4);
        Assert.Equal(["link", "link"], messages.Skip(2).Select(m => m.Data["kind"]).ToArray());
        Assert.Equal(new[] { tokens["sender"], tokens["tablet"] }.Order(), messages.Skip(2).Select(m => m.Token).Order());

        AssertNoTokenLogged(logs, tokens.Values);
    }

    [Fact]
    public async Task Tokens_FCM_says_are_gone_or_invalid_are_removed_and_others_are_kept()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var api = PushApi(fcm, logs);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var unregistered = await SignedIn.As(api, subject);
        using var invalid = await SignedIn.As(api, subject);
        using var badMessage = await SignedIn.As(api, subject);
        using var busy = await SignedIn.As(api, subject);
        using var wrongProject = await SignedIn.As(api, subject);
        using var mismatch = await SignedIn.As(api, subject);

        var tokens = Enumerable.Range(0, 6).Select(_ => DeviceTests.PushToken()).ToArray();
        await SetToken(unregistered, tokens[0]);
        await SetToken(invalid, tokens[1]);
        await SetToken(badMessage, tokens[2]);
        await SetToken(busy, tokens[3]);
        await SetToken(wrongProject, tokens[4]);
        await SetToken(mismatch, tokens[5]);

        fcm.Answer(tokens[0], FcmAnswer.Unregistered);
        fcm.Answer(tokens[1], FcmAnswer.InvalidToken);
        fcm.Answer(tokens[2], FcmAnswer.InvalidMessage);
        fcm.Answer(tokens[3], FcmAnswer.Unavailable);
        fcm.Answer(tokens[4], FcmAnswer.ProjectNotFound);
        fcm.Answer(tokens[5], FcmAnswer.SenderIdMismatch);

        Assert.Equal(HttpStatusCode.Created,
            (await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);

        // Six first tries, and the busy one again after a second
        var messages = await fcm.WaitFor(7);
        Assert.Equal(2, messages.Count(m => m.Token == tokens[3]));

        await Eventually(async () => !await HasPush(unregistered) && !await HasPush(invalid));

        // A refusal of the message, not the token, keeps the token, and so do a busy FCM, a 404 that isn't
        // UNREGISTERED and a key from another project: those are the same for every device, so dropping the token
        // would drop them all
        Assert.True(await HasPush(badMessage));
        Assert.True(await HasPush(busy));
        Assert.True(await HasPush(wrongProject));
        Assert.True(await HasPush(mismatch));

        var removed = logs.All.Where(e => e.Category == typeof(Passel.Api.Devices.PushTokens).FullName).ToList();
        Assert.Equal(2, removed.Count);
        Assert.All(removed, e => Assert.Equal(LogLevel.Information, e.Level));

        // The refused message is a bug, so it is an Error, which alerts (docs/monitoring.md)
        foreach (var code in new[] { "INVALID_ARGUMENT", "NOT_FOUND", "SENDER_ID_MISMATCH" })
            Assert.Contains(logs.All, e => e.Category == typeof(FcmClient).FullName && e.Level == LogLevel.Error &&
                                           e.Rendered.Contains(code));

        AssertNoTokenLogged(logs, tokens);
    }

    [Fact]
    public async Task A_push_FCM_keeps_refusing_as_busy_is_given_up_with_a_warning()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var api = PushApi(fcm, logs);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var phone = await SignedIn.As(api, subject);
        var token = DeviceTests.PushToken();
        await SetToken(phone, token);

        fcm.Answer(token, Enumerable.Repeat(FcmAnswer.Unavailable, PushDispatcher.MaxAttempts).ToArray());

        Assert.Equal(HttpStatusCode.Created,
            (await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);

        // 1 + 2 + 4 seconds between the four tries
        await fcm.WaitFor(PushDispatcher.MaxAttempts);
        var gaveUp = await logs.WaitFor(typeof(PushDispatcher).FullName!, 2);

        Assert.Contains(gaveUp, e => e.Level == LogLevel.Warning && e.Rendered.Contains("Gave up"));
        Assert.True(await HasPush(phone));
        AssertNoTokenLogged(logs, [token]);
    }

    [Fact]
    public async Task A_credentials_refusal_or_a_wait_past_a_minute_is_tried_once_and_keeps_the_token()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var api = PushApi(fcm, logs);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var refused = await SignedIn.As(api, subject);
        using var waiting = await SignedIn.As(api, subject);
        var tokens = new[] { DeviceTests.PushToken(), DeviceTests.PushToken() };
        await SetToken(refused, tokens[0]);
        await SetToken(waiting, tokens[1]);

        // THIRD_PARTY_AUTH_ERROR comes as a 401, which a new access token can't fix
        fcm.Answer(tokens[0], FcmAnswer.ThirdPartyAuthError);
        fcm.Answer(tokens[1], FcmAnswer.Unavailable with { RetryAfter = 120 });

        Assert.Equal(HttpStatusCode.Created,
            (await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);

        await fcm.WaitFor(2);
        var gaveUp = await logs.WaitFor(typeof(PushDispatcher).FullName!, 2);

        // No second try: not with a new access token, and not before FCM's two minutes are up
        await Task.Delay(TimeSpan.FromSeconds(2), Ct);
        Assert.Equal(2, fcm.Messages.Count);
        Assert.Equal(1, fcm.AccessTokens);

        Assert.Contains(logs.All, e => e.Category == typeof(FcmClient).FullName && e.Level == LogLevel.Error &&
                                       e.Rendered.Contains("THIRD_PARTY_AUTH_ERROR"));
        Assert.Contains(gaveUp, e => e.Level == LogLevel.Warning && e.Rendered.Contains("Gave up"));
        Assert.True(await HasPush(refused));
        Assert.True(await HasPush(waiting));
    }

    [Fact]
    public async Task A_rate_limited_token_endpoint_is_tried_again_without_an_error()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var api = PushApi(fcm, logs);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var phone = await SignedIn.As(api, subject);
        await SetToken(phone, DeviceTests.PushToken());

        fcm.TokenAnswers.Enqueue(FcmAnswer.TokenRateLimited);

        Assert.Equal(HttpStatusCode.Created,
            (await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);

        // The second sign-in, a second later, works and the push goes
        Assert.Single(await fcm.WaitFor(1));
        Assert.Equal(2, fcm.TokenRequests);
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task A_token_endpoint_asking_for_a_long_wait_gives_the_push_up_without_asking_again()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var api = PushApi(fcm, logs);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var phone = await SignedIn.As(api, subject);
        await SetToken(phone, DeviceTests.PushToken());

        fcm.TokenAnswers.Enqueue(FcmAnswer.TokenRateLimited with { RetryAfter = 120 });

        Assert.Equal(HttpStatusCode.Created,
            (await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);

        var gaveUp = await logs.WaitFor(typeof(PushDispatcher).FullName!, 2);
        Assert.Contains(gaveUp, e => e.Level == LogLevel.Warning && e.Rendered.Contains("Gave up"));

        // Not a second sign-in a second later, before Google's two minutes are up
        await Task.Delay(TimeSpan.FromSeconds(2), Ct);
        Assert.Equal(1, fcm.TokenRequests);
        Assert.Empty(fcm.Messages);
    }

    [Fact]
    public void A_full_queue_drops_a_push_with_a_warning()
    {
        using var logs = new CapturedLogs();
        using var factory = LoggerFactory.Create(b => b.AddProvider(logs));
        var queue = new PushQueue(true, factory.CreateLogger<PushQueue>());

        // Nothing reads it, so the 1,025th job finds it full
        for (var i = 0; i <= 1024; i++)
            queue.Enqueue(new(Guid.NewGuid(), null, "x7Kp2mQ9vR4tL8wN3bZ6cHf", "note"));

        var line = Assert.Single(logs.All);
        Assert.Equal(LogLevel.Warning, line.Level);
        Assert.Contains("push queue is full", line.Rendered);
    }

    [Fact]
    public async Task A_send_does_not_wait_for_FCM()
    {
        await using var fcm = await FakeFcm.Start();
        await using var api = PushApi(fcm, null);

        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var phone = await SignedIn.As(api, subject);
        var token = DeviceTests.PushToken();
        await SetToken(phone, token);

        // FCM busy for the first three tries: the push takes 7 seconds, the send doesn't
        fcm.Answer(token, FcmAnswer.Unavailable, FcmAnswer.Unavailable, FcmAnswer.Unavailable);

        var started = System.Diagnostics.Stopwatch.StartNew();
        Assert.Equal(HttpStatusCode.Created,
            (await sender.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);
        Assert.True(started.Elapsed < TimeSpan.FromSeconds(3), $"The send took {started.Elapsed}");

        Assert.Equal(4, (await fcm.WaitFor(4)).Count);
    }

    [Fact]
    public async Task Without_a_key_push_is_off_the_API_runs_and_Production_warns_once()
    {
        using var logs = new CapturedLogs();
        await using var production = new ApiFactory(fixture.ConnectionString, "Production", logs);
        production.StartServer();

        // Production can't reach the fake Google over http, so the tokens are made as a sign-in would make them
        var services = production.Services;
        var user = await services.GetRequiredService<Passel.Api.Users.UserAccounts>()
            .FindOrCreateSignedInUser(new(FakeGoogle.Issuer, FakeGoogle.NewSubject(), "Prod User"), Ct) ??
                   throw new InvalidOperationException("The signup cap refused the user");

        var (sessionId, _) = (await services.GetRequiredService<Installations>().Create(user.Id, Ct))!.Value;
        using var bearer = production.CreateBearerClient(services.GetRequiredService<AccessTokens>()
            .Issue(services.GetRequiredService<PublicIds>().Encode(user.Id), sessionId));

        Assert.Equal(HttpStatusCode.NoContent,
            (await bearer.PutAsJsonAsync("/api/devices/current/push", new { token = DeviceTests.PushToken() }, Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Created,
            (await bearer.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);

        Assert.False(services.GetRequiredService<PushQueue>().Enabled);
        Assert.Null(services.GetService<FcmClient>());

        var warnings = logs.All.Where(e => e.Category == typeof(PushDispatcher).FullName).ToList();
        var warning = Assert.Single(warnings);
        Assert.Equal(LogLevel.Warning, warning.Level);
        Assert.Contains("PASSEL_FCM_SERVICE_ACCOUNT_KEY", warning.Rendered);
    }

    [Theory]
    [InlineData("not base64 or JSON!", "is neither JSON nor base64")]
    [InlineData("""{ "type": "authorized_user" }""", "is not a service account's JSON key")]
    public async Task A_key_that_cannot_be_read_turns_push_off_with_an_Error_and_the_API_runs(string key, string error)
    {
        using var logs = new CapturedLogs();
        await using var api = new ApiFactory(fixture.ConnectionString, "Development", logs,
            new Dictionary<string, string> { ["Push:Fcm:ServiceAccountKey"] = key });
        api.StartServer();

        // The .env every release reads holds the key, so stopping would take a rollback down too
        using var device = await SignedIn.As(api, FakeGoogle.NewSubject());
        Assert.Equal(HttpStatusCode.Created,
            (await device.Client.PostAsJsonAsync("/api/items", new { kind = "note", text = "hello" }, Ct)).StatusCode);
        Assert.False(api.Services.GetRequiredService<PushQueue>().Enabled);

        var line = Assert.Single(logs.All, e => e.Category == typeof(PushDispatcher).FullName);
        Assert.Equal(LogLevel.Error, line.Level);
        Assert.Contains(error, line.Rendered);
        Assert.Contains("PASSEL_FCM_SERVICE_ACCOUNT_KEY", line.Rendered);
        Assert.DoesNotContain(key, line.Rendered);
    }

    [Fact]
    public async Task Outside_Development_FCM_must_be_reached_over_https()
    {
        await using var fcm = await FakeFcm.Start();
        using var logs = new CapturedLogs();
        await using var production = new ApiFactory(fixture.ConnectionString, "Production", logs, fcm.Settings);
        production.StartServer();

        Assert.False(production.Services.GetRequiredService<PushQueue>().Enabled);
        var line = Assert.Single(logs.All, e => e.Category == typeof(PushDispatcher).FullName);
        Assert.Equal(LogLevel.Error, line.Level);
        Assert.Contains("must be https", line.Rendered);
    }

    [Fact]
    public async Task A_development_device_is_pushed_to_when_another_development_client_sends()
    {
        await using var fcm = await FakeFcm.Start();
        await using var api = PushApi(fcm, null);

        // As a debug Android build and the web app run against one local API, both signed in as the same user
        var user = Users.New();
        using var phone = api.CreateClient($"{user} android");
        using var web = api.CreateClient(user);
        var token = DeviceTests.PushToken();
        Assert.Equal(HttpStatusCode.NoContent,
            (await phone.PutAsJsonAsync("/api/devices/current/push", new { token }, Ct)).StatusCode);

        using var sent = await web.PostAsJsonAsync("/api/items", new { kind = "note", text = "to the phone" }, Ct);
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);

        var message = Assert.Single(await fcm.WaitFor(1));
        Assert.Equal(token, message.Token);
        Assert.Equal((await sent.ReadJson()).GetProperty("id").GetString(), message.Data["itemId"]);

        // What the phone sends itself is never pushed back to it
        using var own = await phone.PostAsJsonAsync("/api/items", new { kind = "note", text = "from the phone" }, Ct);
        Assert.Equal(HttpStatusCode.Created, own.StatusCode);
        await Task.Delay(TimeSpan.FromSeconds(1), Ct);
        Assert.Single(fcm.Messages);
    }

    private ApiFactory PushApi(FakeFcm fcm, CapturedLogs? logs)
    {
        var api = new ApiFactory(fixture.ConnectionString, "Development", logs, fcm.Settings);
        api.StartServer();

        return api;
    }

    private static async Task SetToken(SignedIn device, string token) =>
        Assert.Equal(HttpStatusCode.NoContent,
            (await device.Client.PutAsJsonAsync("/api/devices/current/push", new { token }, Ct)).StatusCode);

    private static async Task<string> CurrentId(SignedIn device) =>
        (await (await device.Client.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices").EnumerateArray()
        .Single(d => d.GetProperty("current").GetBoolean()).GetProperty("id").GetString()!;

    private static async Task<bool> HasPush(SignedIn device) =>
        (await (await device.Client.GetAsync("/api/devices", Ct)).ReadJson()).GetProperty("devices").EnumerateArray()
        .Single(d => d.GetProperty("current").GetBoolean()).GetProperty("push").GetBoolean();

    private static async Task Eventually(Func<Task<bool>> condition)
    {
        var deadline = DateTime.UtcNow.AddSeconds(10);

        while (!await condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "The condition never held");
            await Task.Delay(100, Ct);
        }
    }

    /// <summary>Logs never hold a push token (decision 0011), in any entry, the request log's included.</summary>
    private static void AssertNoTokenLogged(CapturedLogs logs, IEnumerable<string> tokens)
    {
        var all = logs.All;
        Assert.NotEmpty(all);

        foreach (var token in tokens)
            Assert.DoesNotContain(all, e => e.Rendered.Contains(token, StringComparison.Ordinal) ||
                                            e.Rendered.Contains(token[..20], StringComparison.Ordinal));
    }
}
