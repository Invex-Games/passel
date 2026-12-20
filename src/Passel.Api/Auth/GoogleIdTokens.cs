using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Protocols;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using Microsoft.IdentityModel.Tokens;

namespace Passel.Api.Auth;

/// <summary>
///     Who a Google ID token says signed in: its issuer, in its <c>https://</c> form, and subject. The email is there
///     only when Google says it is verified, and only to check the signup allow list (decision 0006): it is never
///     stored or logged, and users are never keyed by it (decision 0005).
/// </summary>
public sealed record GoogleIdentity(string Issuer, string Subject, string? Name, string? VerifiedEmail = null);

/// <summary>
///     Checks Google ID tokens: the signature against Google's published keys, which are fetched from its discovery
///     document and cached (and fetched again when a token names a key not seen yet), the issuer, the audience (one of
///     the configured client ids), the expiry, and the nonce the client gave Google.
/// </summary>
/// <remarks>Owns its HttpClient, which the container disposes with it at shutdown.</remarks>
public sealed partial class GoogleIdTokens : IDisposable
{
    /// <summary>The longest subject kept: Google's are 21 digits, and OpenID Connect allows 255 ASCII characters.</summary>
    private const int MaxSubjectLength = 255;

    private static readonly JsonWebTokenHandler Handler = new() { MapInboundClaims = false };

    private readonly ConfigurationManager<OpenIdConnectConfiguration> _keys;
    private readonly HttpClient _http;
    private readonly ILogger<GoogleIdTokens> _logger;
    private readonly TokenValidationParameters _parameters;

    public GoogleIdTokens(GoogleOptions options, HttpClient http, bool allowHttp,
        ILogger<GoogleIdTokens> logger)
    {
        _http = http;
        _logger = logger;

        // An empty list would make the audience check meaningless, so it is refused here as well as at startup
        if (options.ClientIds is not { Length: > 0 } clientIds || clientIds.Any(string.IsNullOrWhiteSpace))
            throw new InvalidOperationException(
                $"{AuthOptions.SectionName}:Google:{nameof(GoogleOptions.ClientIds)} must name at least one client id");

        _keys = new ConfigurationManager<OpenIdConnectConfiguration>(options.MetadataAddress,
            new OpenIdConnectConfigurationRetriever(),
            new HttpDocumentRetriever(http) { RequireHttps = !allowHttp });

        _parameters = new()
        {
            ConfigurationManager = _keys,
            ValidIssuers = options.Issuers,
            ValidAudiences = clientIds,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
            RequireSignedTokens = true,
            RequireExpirationTime = true,
            ClockSkew = TimeSpan.FromMinutes(1),
        };
    }

    public void Dispose() => _http.Dispose();

    /// <summary>The identity the token proves, or null when it is refused.</summary>
    /// <remarks>
    ///     Throws when Google's keys can't be fetched, so that a sign-in Google can't check is a server fault (500,
    ///     logged at Error, which alerts) rather than a refusal.
    /// </remarks>
    public async Task<GoogleIdentity?> Validate(string idToken, string nonce, CancellationToken cancellationToken)
    {
        // Cached; fetched again twice a day, or when a token names a key not seen yet
        await _keys.GetConfigurationAsync(cancellationToken);

        var result = await Handler.ValidateTokenAsync(idToken, _parameters);

        if (!result.IsValid)
        {
            // The reason only: never the token
            LogRefused(result.Exception?.GetType().Name ?? "unknown");

            return null;
        }

        var token = (JsonWebToken)result.SecurityToken;

        if (!token.TryGetPayloadValue<string>(JwtRegisteredClaimNames.Nonce, out var tokenNonce) ||
            !string.Equals(tokenNonce, nonce, StringComparison.Ordinal))
        {
            LogRefused("nonce");

            return null;
        }

        if (token.Subject is not { Length: > 0 and <= MaxSubjectLength } subject || token.Issuer is not { Length: > 0 } issuer)
        {
            LogRefused("subject");

            return null;
        }

        token.TryGetPayloadValue<string>("name", out var name);

        return new(CanonicalIssuer(issuer), subject, Shown(name), VerifiedEmail(token));
    }

    /// <summary>The longest name the contract allows.</summary>
    private const int MaxNameLength = 256;

    /// <summary>The profile's name as the contract allows it: null when blank, and cut to 256 code units.</summary>
    internal static string? Shown(string? name)
    {
        if (string.IsNullOrWhiteSpace(name))
            return null;

        if (name.Length <= MaxNameLength)
            return name;

        // Never split a surrogate pair
        var cut = char.IsHighSurrogate(name[MaxNameLength - 1]) ? MaxNameLength - 1 : MaxNameLength;

        return name[..cut];
    }

    /// <summary>
    ///     The token's email when its <c>email_verified</c> is true, which Google writes as a boolean (or, in older
    ///     tokens, the string "true"); otherwise null. A token has an email only when the client asked for the
    ///     <c>email</c> scope.
    /// </summary>
    internal static string? VerifiedEmail(JsonWebToken token)
    {
        if (!token.TryGetPayloadValue<string>("email", out var email) || string.IsNullOrWhiteSpace(email))
            return null;

        var verified = token.TryGetPayloadValue<bool>("email_verified", out var flag)
            ? flag
            : token.TryGetPayloadValue<string>("email_verified", out var text) &&
              string.Equals(text, "true", StringComparison.OrdinalIgnoreCase);

        return verified ? email : null;
    }

    /// <summary>Google's issuer with or without its scheme is one issuer: users are keyed by the <c>https://</c> form.</summary>
    internal static string CanonicalIssuer(string issuer) =>
        issuer.Contains("://", StringComparison.Ordinal) ? issuer : "https://" + issuer;

    [LoggerMessage(LogLevel.Information, "Refused a Google ID token: {Reason}")]
    private partial void LogRefused(string reason);
}
