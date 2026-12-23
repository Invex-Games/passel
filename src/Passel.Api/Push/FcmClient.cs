using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Passel.Api.Push;

/// <summary>How FCM delivers a message to a phone that is asleep. One that is awake gets either at once.</summary>
public enum PushPriority
{
    /// <summary>It may wait until the phone wakes.</summary>
    Normal,

    /// <summary>
    ///     At once, waking the phone. For a message that shows the user something: FCM may lower the priority of an app
    ///     whose high-priority messages don't.
    /// </summary>
    High,
}

/// <summary>What became of one push.</summary>
public enum PushOutcome
{
    /// <summary>FCM took the message.</summary>
    Sent,

    /// <summary>FCM says the token is no longer valid: delete it.</summary>
    Unregistered,

    /// <summary>It may work later: FCM was busy or unreachable.</summary>
    Retry,

    /// <summary>It won't work by trying again. Already logged.</summary>
    Failed,
}

/// <summary>One push's outcome, and for <see cref="PushOutcome.Retry" /> how long FCM asked to wait, if it did.</summary>
public readonly record struct PushResult(PushOutcome Outcome, TimeSpan? RetryAfter = null);

/// <summary>
///     Sends data messages through FCM's HTTP v1 API (decision 0012), signed in as the service account in the configured
///     key, whose only role is Firebase Cloud Messaging. It swaps a JWT signed with the key's private key for an OAuth
///     access token (Google's JWT bearer grant), and keeps that until shortly before it expires.
/// </summary>
/// <remarks>
///     Nothing here logs a push token, an access token or a response body: an error is logged by its HTTP status and
///     FCM's error code only.
/// </remarks>
public sealed partial class FcmClient : IDisposable
{
    public const string Scope = "https://www.googleapis.com/auth/firebase.messaging";

    /// <summary>How long a signed assertion lasts; Google takes at most an hour.</summary>
    private static readonly TimeSpan AssertionLifetime = TimeSpan.FromHours(1);

    /// <summary>An access token is replaced this long before it expires.</summary>
    private static readonly TimeSpan RefreshMargin = TimeSpan.FromMinutes(5);

    /// <summary>After Google refuses the key, how long before asking again, so a revoked key logs once a minute, not once a push.</summary>
    private static readonly TimeSpan RefusedBackoff = TimeSpan.FromMinutes(1);

    private static readonly JsonWebTokenHandler Handler = new() { SetDefaultTimesOnTokenCreation = false };

    private readonly ServiceAccountKey _key;
    private readonly RSA _rsa;
    private readonly Uri _tokenUri;
    private readonly Uri _sendUri;
    private readonly HttpClient _http;
    private readonly TimeProvider _time;
    private readonly ILogger<FcmClient> _logger;
    private readonly SemaphoreSlim _tokenLock = new(1, 1);

    private string? _accessToken;
    private DateTimeOffset _accessTokenRenewAt;
    private DateTimeOffset _refusedUntil;

    /// <param name="allowHttp">Development only: a test's fake FCM and token endpoint are on http.</param>
    public FcmClient(string configuredKey, Uri endpoint, HttpClient http, bool allowHttp, TimeProvider time,
        ILogger<FcmClient> logger)
    {
        (_key, _rsa, _tokenUri, _sendUri) = Load(configuredKey, endpoint, allowHttp);
        _http = http;
        _time = time;
        _logger = logger;
    }

    /// <summary>
    ///     Throws <see cref="InvalidOperationException" />, with a message that names the setting and never quotes the
    ///     key, when the key can't be read or FCM can't be reached safely with it. Checked at startup, before the
    ///     client is made.
    /// </summary>
    public static void Check(string configuredKey, Uri endpoint, bool allowHttp) =>
        Load(configuredKey, endpoint, allowHttp).PrivateKey.Dispose();

    private static (ServiceAccountKey Key, RSA PrivateKey, Uri TokenUri, Uri SendUri) Load(string configuredKey,
        Uri endpoint, bool allowHttp)
    {
        var (key, rsa) = ServiceAccountKey.Parse(configuredKey);
        var tokenUri = new Uri(key.TokenUri ?? "https://oauth2.googleapis.com/token");
        var sendUri = new Uri(endpoint, $"v1/projects/{Uri.EscapeDataString(key.ProjectId!)}/messages:send");

        if (!allowHttp && (tokenUri.Scheme != Uri.UriSchemeHttps || sendUri.Scheme != Uri.UriSchemeHttps))
        {
            rsa.Dispose();

            throw new InvalidOperationException(
                $"{FcmOptions.SectionName}: FCM and the key's token_uri must be https outside Development");
        }

        return (key, rsa, tokenUri, sendUri);
    }

    /// <summary>The Firebase project the key belongs to.</summary>
    public string ProjectId => _key.ProjectId!;

    /// <summary>
    ///     Sends one data message to one token. It sets no time to live, so FCM keeps the message for a phone it can't
    ///     reach for its longest, four weeks, and no collapse key, so no message replaces another (decision 0018).
    /// </summary>
    public async Task<PushResult> Send(string token, IReadOnlyDictionary<string, string> data, PushPriority priority,
        CancellationToken cancellationToken)
    {
        string accessToken;

        try
        {
            if (await AccessToken(cancellationToken) is not { } current)
                return new(PushOutcome.Failed);

            accessToken = current;
        }
        catch (Exception ex) when (IsTransient(ex, cancellationToken))
        {
            LogTokenEndpointUnreachable(ex.GetType().Name);

            return new(PushOutcome.Retry, (ex as TokenEndpointBusyException)?.RetryAfter);
        }

        using var request = new HttpRequestMessage(HttpMethod.Post, _sendUri)
        {
            Content = JsonContent.Create(new
            {
                message = new
                {
                    token,
                    data,
                    android = new { priority = priority == PushPriority.High ? "HIGH" : "NORMAL" },
                },
            }),
        };

        request.Headers.Authorization = new("Bearer", accessToken);

        HttpResponseMessage response;

        try
        {
            response = await _http.SendAsync(request, cancellationToken);
        }
        catch (Exception ex) when (IsTransient(ex, cancellationToken))
        {
            LogFcmUnreachable(ex.GetType().Name);

            return new(PushOutcome.Retry);
        }

        using (response)
        {
            if (response.IsSuccessStatusCode)
                return new(PushOutcome.Sent);

            var error = await FcmError.Read(response, cancellationToken);
            var status = (int)response.StatusCode;

            // The token is gone (UNREGISTERED), or isn't a token at all: an INVALID_ARGUMENT that names the message's
            // token. Only those drop it. Any other INVALID_ARGUMENT, or a 404 without UNREGISTERED (a wrong project),
            // is the same for every device, so it is a bug or a setup mistake, and dropping tokens for it would lose
            // them all
            if (error.Code is "UNREGISTERED" || (error.Code is "INVALID_ARGUMENT" && error.TokenIsInvalid))
                return new(PushOutcome.Unregistered);

            switch (response.StatusCode)
            {
                // FCM's own refusal of the project's credentials, answered with 401: a new access token can't fix it
                case HttpStatusCode.Unauthorized when error.Code is "THIRD_PARTY_AUTH_ERROR":
                    LogFcmRefusedKey(status, error.Code);

                    return new(PushOutcome.Failed);

                // The access token expired early or was revoked: drop it, and the retry gets a new one
                case HttpStatusCode.Unauthorized:
                    await ForgetAccessToken(accessToken);

                    return new(PushOutcome.Retry);

                case HttpStatusCode.TooManyRequests or HttpStatusCode.InternalServerError or HttpStatusCode.BadGateway
                    or HttpStatusCode.ServiceUnavailable or HttpStatusCode.GatewayTimeout:
                    return new(PushOutcome.Retry, RetryAfter(response));

                // PERMISSION_DENIED, SENDER_ID_MISMATCH: the key or the project is set up wrong,
                // or the key is another project's than the app's, and every push fails. No token is dropped
                case HttpStatusCode.Forbidden:
                    LogFcmRefusedKey(status, error.Code ?? error.Status);

                    return new(PushOutcome.Failed);

                default:
                    LogFcmRefusedMessage(status, error.Code ?? error.Status);

                    return new(PushOutcome.Failed);
            }
        }
    }

    public void Dispose()
    {
        _http.Dispose();
        _rsa.Dispose();
        _tokenLock.Dispose();
    }

    /// <summary>The current access token, a new one when it is close to expiring, or null when Google refuses the key.</summary>
    private async Task<string?> AccessToken(CancellationToken cancellationToken)
    {
        await _tokenLock.WaitAsync(cancellationToken);

        try
        {
            var now = _time.GetUtcNow();

            if (_accessToken is not null && now < _accessTokenRenewAt)
                return _accessToken;

            if (now < _refusedUntil)
                return null;

            using var form = new FormUrlEncodedContent(new Dictionary<string, string>
            {
                ["grant_type"] = "urn:ietf:params:oauth:grant-type:jwt-bearer",
                ["assertion"] = Assertion(now),
            });
            using var response = await _http.PostAsync(_tokenUri, form, cancellationToken);

            if (!response.IsSuccessStatusCode)
            {
                // Google's own trouble, or too many sign-ins at once: the key is fine, so try again
                if ((int)response.StatusCode >= 500 || response.StatusCode == HttpStatusCode.TooManyRequests)
                    throw new TokenEndpointBusyException(response.StatusCode, RetryAfter(response));

                // invalid_grant and the like: a deleted or revoked key, or a clock far off
                _refusedUntil = now + RefusedBackoff;
                LogKeyRefused((int)response.StatusCode, await OAuthError(response, cancellationToken));

                return null;
            }

            var body = await response.Content.ReadFromJsonAsync<TokenResponse>(cancellationToken);

            if (body is not { AccessToken.Length: > 0 })
                throw new HttpRequestException("The token endpoint's answer had no access token");

            _accessToken = body.AccessToken;
            _accessTokenRenewAt = now + TimeSpan.FromSeconds(Math.Max(0, body.ExpiresIn)) - RefreshMargin;

            return _accessToken;
        }
        finally
        {
            _tokenLock.Release();
        }
    }

    private async Task ForgetAccessToken(string accessToken)
    {
        await _tokenLock.WaitAsync();

        try
        {
            if (_accessToken == accessToken)
                _accessToken = null;
        }
        finally
        {
            _tokenLock.Release();
        }
    }

    private string Assertion(DateTimeOffset now) => Handler.CreateToken(new SecurityTokenDescriptor
    {
        Issuer = _key.ClientEmail,
        Audience = _tokenUri.ToString(),
        Claims = new Dictionary<string, object> { ["scope"] = Scope },
        Subject = new ClaimsIdentity(),
        IssuedAt = now.UtcDateTime,
        Expires = (now + AssertionLifetime).UtcDateTime,
        SigningCredentials = new(new RsaSecurityKey(_rsa) { KeyId = _key.PrivateKeyId }, SecurityAlgorithms.RsaSha256),
    });

    /// <summary>A network failure or a timeout, not the caller giving up.</summary>
    /// <summary>The token endpoint's 429 or 5xx, with its <c>Retry-After</c>, which the push's next try waits for.</summary>
    private sealed class TokenEndpointBusyException(HttpStatusCode status, TimeSpan? retryAfter)
        : HttpRequestException($"The token endpoint answered {(int)status}", null, status)
    {
        public TimeSpan? RetryAfter { get; } = retryAfter;
    }

    private static bool IsTransient(Exception ex, CancellationToken cancellationToken) =>
        ex is HttpRequestException or JsonException ||
        (ex is TaskCanceledException && !cancellationToken.IsCancellationRequested);

    private static TimeSpan? RetryAfter(HttpResponseMessage response) =>
        response.Headers.RetryAfter switch
        {
            { Delta: { } delta } => delta,
            { Date: { } date } => date - DateTimeOffset.UtcNow,
            _ => null,
        };

    /// <summary>The <c>error</c> code of an OAuth error answer, such as <c>invalid_grant</c>, and nothing else of it.</summary>
    private static async Task<string?> OAuthError(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        try
        {
            using var document = await JsonDocument.ParseAsync(await response.Content.ReadAsStreamAsync(cancellationToken),
                cancellationToken: cancellationToken);

            return document.RootElement.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.String
                ? Short(error.GetString())
                : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>A code from an error answer, cut short and to word characters, so a log line can't carry anything else.</summary>
    internal static string? Short(string? code) =>
        code is null ? null : new string(code.Where(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-').Take(64).ToArray());

    private sealed record TokenResponse(
        [property: System.Text.Json.Serialization.JsonPropertyName("access_token")] string? AccessToken,
        [property: System.Text.Json.Serialization.JsonPropertyName("expires_in")] int ExpiresIn);

    /// <summary>
    ///     What FCM's error answer says: its status, its FCM error code, and whether a bad-request detail names the
    ///     message's token.
    /// </summary>
    private sealed record FcmError(string? Status, string? Code, bool TokenIsInvalid)
    {
        public static async Task<FcmError> Read(HttpResponseMessage response, CancellationToken cancellationToken)
        {
            try
            {
                using var document = await JsonDocument.ParseAsync(
                    await response.Content.ReadAsStreamAsync(cancellationToken), cancellationToken: cancellationToken);

                if (!document.RootElement.TryGetProperty("error", out var error) || error.ValueKind != JsonValueKind.Object)
                    return new(null, null, false);

                var status = error.TryGetProperty("status", out var s) && s.ValueKind == JsonValueKind.String
                    ? Short(s.GetString())
                    : null;

                string? code = null;
                var tokenIsInvalid = false;

                if (error.TryGetProperty("details", out var details) && details.ValueKind == JsonValueKind.Array)
                    foreach (var detail in details.EnumerateArray().Where(d => d.ValueKind == JsonValueKind.Object))
                    {
                        if (detail.TryGetProperty("errorCode", out var c) && c.ValueKind == JsonValueKind.String)
                            code ??= Short(c.GetString());

                        if (detail.TryGetProperty("fieldViolations", out var violations) &&
                            violations.ValueKind == JsonValueKind.Array)
                            tokenIsInvalid |= violations.EnumerateArray().Any(v =>
                                v.ValueKind == JsonValueKind.Object &&
                                v.TryGetProperty("field", out var field) &&
                                field.ValueKind == JsonValueKind.String &&
                                field.GetString() == "message.token");
                    }

                return new(status, code ?? status, tokenIsInvalid);
            }
            catch (JsonException)
            {
                return new(null, null, false);
            }
        }
    }

    [LoggerMessage(LogLevel.Error,
        "Push is failing: Google refused the FCM service account key with {Status} {Error}. Check the key in PASSEL_FCM_SERVICE_ACCOUNT_KEY (docs/deploying.md)")]
    private partial void LogKeyRefused(int status, string? error);

    [LoggerMessage(LogLevel.Error,
        "Push is failing: FCM refused the service account with {Status} {Error}. Check that it holds the Firebase Cloud Messaging role (docs/deploying.md)")]
    private partial void LogFcmRefusedKey(int status, string? error);

    [LoggerMessage(LogLevel.Error, "FCM refused a push message with {Status} {Error}")]
    private partial void LogFcmRefusedMessage(int status, string? error);

    [LoggerMessage(LogLevel.Information, "Could not reach Google's token endpoint for FCM: {Error}")]
    private partial void LogTokenEndpointUnreachable(string error);

    [LoggerMessage(LogLevel.Information, "Could not reach FCM: {Error}")]
    private partial void LogFcmUnreachable(string error);
}
