namespace Passel.Api.Auth;

/// <summary>The <c>Auth</c> configuration section: Passel's own tokens and Google sign-in (decision 0017).</summary>
public sealed class AuthOptions
{
    public const string SectionName = "Auth";

    /// <summary>
    ///     The key that signs and checks access tokens: at least 32 random bytes, base64. A secret outside
    ///     Development, where the API refuses to start without it. Development makes a new one at every start when
    ///     it is unset, so a restart signs every development client out of its Bearer tokens (the Dev scheme needs
    ///     none).
    /// </summary>
    public string? SigningKey { get; set; }

    /// <summary>How long an access token lasts. Decision 0017 says 15 minutes.</summary>
    public TimeSpan AccessTokenLifetime { get; set; } = TimeSpan.FromMinutes(15);

    /// <summary>How long a refresh token lasts unused. Decision 0017 says 90 days.</summary>
    public TimeSpan RefreshTokenLifetime { get; set; } = TimeSpan.FromDays(90);

    public GoogleOptions Google { get; set; } = new();
}

/// <summary>The <c>Auth:Google</c> configuration section.</summary>
public sealed class GoogleOptions
{
    /// <summary>Google's OpenID Connect discovery document, where its signing keys are found.</summary>
    public string MetadataAddress { get; set; } = "https://accounts.google.com/.well-known/openid-configuration";

    /// <summary>
    ///     The issuers an ID token may name. Google writes either form; both are the same issuer, and users are keyed
    ///     by its <c>https://</c> form.
    /// </summary>
    public string[] Issuers { get; set; } = ["https://accounts.google.com", "accounts.google.com"];

    /// <summary>
    ///     The OAuth client ids an ID token's audience may be: web, extension and Android. Public values; the API
    ///     refuses to start outside Development when there are none.
    /// </summary>
    public string[] ClientIds { get; set; } = [];
}
