using System.Security.Claims;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Passel.Api.Auth;

/// <summary>
///     Passel's access tokens: JWTs signed with HMAC-SHA256 under <see cref="AuthOptions.SigningKey" />, which only this
///     API makes and checks. <c>sub</c> is the user's public id, never the Guid behind it, and <c>sid</c> names the
///     installation whose refresh token the token came from.
/// </summary>
public sealed class AccessTokens(SymmetricSecurityKey key, TimeSpan lifetime, TimeProvider time)
{
    /// <summary>The <c>iss</c> and <c>aud</c> of every access token.</summary>
    public const string Issuer = "https://passel.link";

    public const string Audience = "passel-api";

    /// <summary>
    ///     The claim that names the installation, by its session id: never by its installation id, which is half its
    ///     refresh tokens and enough to sign it out.
    /// </summary>
    public const string SessionClaim = "sid";

    public const string Algorithm = SecurityAlgorithms.HmacSha256;

    private static readonly JsonWebTokenHandler Handler = new() { SetDefaultTimesOnTokenCreation = false };

    public SymmetricSecurityKey Key => key;

    public TimeSpan Lifetime => lifetime;

    /// <summary>
    ///     A new access token for the user with this public id, from this installation. It lives at least
    ///     <see cref="Lifetime" />, and less than a second more: <c>exp</c> is in whole seconds, so the expiry is rounded
    ///     up to the next one, never down, and the <c>expiresIn</c> a client is given never outlasts the token.
    /// </summary>
    public string Issue(string publicUserId, Guid sessionId)
    {
        var now = time.GetUtcNow().UtcDateTime;
        var expires = now + lifetime;
        var past = expires.Ticks % TimeSpan.TicksPerSecond;

        if (past != 0)
            expires = expires.AddTicks(TimeSpan.TicksPerSecond - past);

        return Handler.CreateToken(new SecurityTokenDescriptor
        {
            Issuer = Issuer,
            Audience = Audience,
            Subject = new ClaimsIdentity([
                new(JwtRegisteredClaimNames.Sub, publicUserId),
                new(SessionClaim, sessionId.ToString("N")),
            ]),
            IssuedAt = now,
            NotBefore = now,
            Expires = expires,
            SigningCredentials = new(key, Algorithm),
        });
    }

    /// <summary>The key from its configured form: base64 of at least 32 bytes.</summary>
    public static SymmetricSecurityKey ParseKey(string configured)
    {
        byte[] bytes;

        try
        {
            bytes = Convert.FromBase64String(configured.Trim());
        }
        catch (FormatException)
        {
            throw new InvalidOperationException($"{AuthOptions.SectionName}:{nameof(AuthOptions.SigningKey)} is not base64");
        }

        if (bytes.Length < 32)
            throw new InvalidOperationException(
                $"{AuthOptions.SectionName}:{nameof(AuthOptions.SigningKey)} is shorter than 32 bytes: make one " +
                "with openssl rand -base64 48");

        return new(bytes);
    }

    /// <summary>A random key, for Development when none is configured.</summary>
    public static SymmetricSecurityKey RandomKey() =>
        new(System.Security.Cryptography.RandomNumberGenerator.GetBytes(48));
}
