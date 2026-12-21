using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>One message the fake FCM was sent: the token it was for, its <c>data</c>, and the whole body as sent.</summary>
internal sealed record FcmMessage(string Token, Dictionary<string, string> Data, string Body);

/// <summary>An answer the fake FCM gives: a status, a body, and a <c>Retry-After</c> in seconds if any.</summary>
internal sealed record FcmAnswer(int Status, string Body, int? RetryAfter = null)
{
    public static readonly FcmAnswer Ok = new(200, """{"name":"projects/passel-test/messages/0:1"}""");

    public static readonly FcmAnswer Unregistered = new(404, """
        {"error":{"code":404,"message":"Requested entity was not found.","status":"NOT_FOUND","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}
        """);

    public static readonly FcmAnswer InvalidToken = new(400, """
        {"error":{"code":400,"message":"The registration token is not a valid FCM registration token","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"INVALID_ARGUMENT"},{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"message.token","description":"Invalid registration token"}]}]}}
        """);

    /// <summary>An INVALID_ARGUMENT about something other than the token, which must not cost the device its token.</summary>
    public static readonly FcmAnswer InvalidMessage = new(400, """
        {"error":{"code":400,"message":"Invalid value at 'message.data'","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"message.data","description":"Invalid value"}]}]}}
        """);

    /// <summary>A 404 that isn't UNREGISTERED, such as a project FCM doesn't know.</summary>
    public static readonly FcmAnswer ProjectNotFound = new(404, """
        {"error":{"code":404,"message":"Requested entity was not found.","status":"NOT_FOUND"}}
        """);

    public static readonly FcmAnswer SenderIdMismatch = new(403, """
        {"error":{"code":403,"message":"SenderId mismatch","status":"PERMISSION_DENIED","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"SENDER_ID_MISMATCH"}]}}
        """);

    /// <summary>FCM's refusal of the project's credentials, which it answers with 401.</summary>
    public static readonly FcmAnswer ThirdPartyAuthError = new(401, """
        {"error":{"code":401,"message":"Auth error from APNS or Web Push Service","status":"UNAUTHENTICATED","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"THIRD_PARTY_AUTH_ERROR"}]}}
        """);

    /// <summary>Google's token endpoint, over its quota for a moment.</summary>
    public static readonly FcmAnswer TokenRateLimited = new(429, """{"error":"rate_limit_exceeded"}""");

    public static readonly FcmAnswer Unavailable = new(503, """
        {"error":{"code":503,"message":"The service is currently unavailable.","status":"UNAVAILABLE"}}
        """);
}

/// <summary>
///     FCM's HTTP v1 send endpoint and Google's OAuth token endpoint, as the API sees them, over http on the loopback
///     address, which only Development accepts. Its service account key, with a key pair made for the run, names its own
///     token endpoint, so the API signs in to it as it would to Google. Tokens answer 200 unless
///     <see cref="Answers" /> says otherwise.
/// </summary>
internal sealed class FakeFcm : IAsyncDisposable
{
    public const string ProjectId = "passel-test";
    private const string ClientEmail = "passel-fcm@passel-test.iam.gserviceaccount.com";

    private readonly WebApplication _app;
    private readonly RSA _rsa = RSA.Create(2048);
    private readonly ConcurrentQueue<FcmMessage> _messages = new();
    private int _accessTokens;
    private int _tokenRequests;

    /// <summary>What to answer for a token, by token: each answer is used once, in order, then 200.</summary>
    public ConcurrentDictionary<string, ConcurrentQueue<FcmAnswer>> Answers { get; } = new();

    /// <summary>What the token endpoint answers next, each once, in order, before it hands out tokens again.</summary>
    public ConcurrentQueue<FcmAnswer> TokenAnswers { get; } = new();

    /// <summary>How many times the token endpoint was asked, answered or not.</summary>
    public int TokenRequests => Volatile.Read(ref _tokenRequests);

    /// <summary>The service account's JSON key, base64, as the server's .env holds it.</summary>
    public string Key { get; private set; } = "";

    /// <summary>The fake FCM's origin, for <c>Push:Fcm:Endpoint</c>.</summary>
    public string Endpoint { get; private set; } = "";

    public IReadOnlyList<FcmMessage> Messages => [.. _messages];

    /// <summary>How many access tokens were handed out.</summary>
    public int AccessTokens => Volatile.Read(ref _accessTokens);

    private FakeFcm(WebApplication app) => _app = app;

    /// <summary>The settings that point an API at this fake.</summary>
    public Dictionary<string, string> Settings => new()
    {
        ["Push:Fcm:ServiceAccountKey"] = Key,
        ["Push:Fcm:Endpoint"] = Endpoint,
    };

    public static async Task<FakeFcm> Start()
    {
        var builder = WebApplication.CreateBuilder(new WebApplicationOptions { EnvironmentName = "Production" });
        builder.WebHost.UseUrls("http://127.0.0.1:0");
        builder.Logging.ClearProviders();
        builder.Configuration["AllowedHosts"] = "*";

        var app = builder.Build();
        var fake = new FakeFcm(app);

        app.MapPost("/token", (Delegate)fake.Token);
        app.MapPost("/v1/projects/{project}/messages:send", fake.Send);

        await app.StartAsync();

        fake.Endpoint = app.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!
            .Addresses.First() + "/";

        var key = JsonSerializer.Serialize(new Dictionary<string, string>
        {
            ["type"] = "service_account",
            ["project_id"] = ProjectId,
            ["private_key_id"] = "fake-fcm-1",
            ["private_key"] = fake._rsa.ExportPkcs8PrivateKeyPem(),
            ["client_email"] = ClientEmail,
            ["client_id"] = "100000000000000000000",
            ["auth_uri"] = "https://accounts.google.com/o/oauth2/auth",
            ["token_uri"] = fake.Endpoint + "token",
        });

        fake.Key = Convert.ToBase64String(Encoding.UTF8.GetBytes(key));

        return fake;
    }

    /// <summary>Makes the next answers for <paramref name="token" /> these, in order.</summary>
    public void Answer(string token, params FcmAnswer[] answers) => Answers[token] = new(answers);

    /// <summary>The messages, once there are <paramref name="count" />, or after 15 seconds.</summary>
    public async Task<IReadOnlyList<FcmMessage>> WaitFor(int count)
    {
        var deadline = DateTime.UtcNow.AddSeconds(15);

        while (_messages.Count < count && DateTime.UtcNow < deadline)
            await Task.Delay(50, TestContext.Current.CancellationToken);

        return Messages;
    }

    public async ValueTask DisposeAsync()
    {
        await _app.DisposeAsync();
        _rsa.Dispose();
    }

    /// <summary>Google's JWT bearer grant: the assertion must be signed with the key's private key and ask for FCM.</summary>
    private async Task<IResult> Token(HttpContext context)
    {
        var form = await context.Request.ReadFormAsync();
        Interlocked.Increment(ref _tokenRequests);

        if (TokenAnswers.TryDequeue(out var refusal))
        {
            if (refusal.RetryAfter is { } wait)
                context.Response.Headers.RetryAfter = wait.ToString(System.Globalization.CultureInfo.InvariantCulture);

            return Results.Text(refusal.Body, "application/json", statusCode: refusal.Status);
        }

        if (form["grant_type"] != "urn:ietf:params:oauth:grant-type:jwt-bearer")
            return Results.Json(new { error = "unsupported_grant_type" }, statusCode: 400);

        var result = await new JsonWebTokenHandler().ValidateTokenAsync(form["assertion"].ToString(), new()
        {
            ValidIssuer = ClientEmail,
            ValidAudience = Endpoint + "token",
            IssuerSigningKey = new RsaSecurityKey(_rsa.ExportParameters(false)),
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
        });

        if (!result.IsValid || (result.Claims.TryGetValue("scope", out var scope) ? scope as string : null) != "https://www.googleapis.com/auth/firebase.messaging")
            return Results.Json(new { error = "invalid_grant" }, statusCode: 400);

        var n = Interlocked.Increment(ref _accessTokens);

        return Results.Json(new Dictionary<string, object>
        {
            ["access_token"] = $"fake-access-{n}",
            ["expires_in"] = 3599,
            ["token_type"] = "Bearer",
        });
    }

    private async Task<IResult> Send(HttpContext context, string project)
    {
        if (!context.Request.Headers.Authorization.ToString().StartsWith("Bearer fake-access-", StringComparison.Ordinal))
            return Results.Json(new { error = new { code = 401, status = "UNAUTHENTICATED" } }, statusCode: 401);

        if (project != ProjectId)
            return Results.Json(new { error = new { code = 403, status = "PERMISSION_DENIED" } }, statusCode: 403);

        using var reader = new StreamReader(context.Request.Body);
        var body = await reader.ReadToEndAsync();
        var message = JsonDocument.Parse(body).RootElement.GetProperty("message");
        var token = message.GetProperty("token").GetString()!;

        _messages.Enqueue(new(token,
            message.GetProperty("data").Deserialize<Dictionary<string, string>>()!,
            body));

        var answer = Answers.TryGetValue(token, out var queue) && queue.TryDequeue(out var next) ? next : FcmAnswer.Ok;

        if (answer.RetryAfter is { } seconds)
            context.Response.Headers.RetryAfter = seconds.ToString(System.Globalization.CultureInfo.InvariantCulture);

        return Results.Text(answer.Body, "application/json", statusCode: answer.Status);
    }
}
