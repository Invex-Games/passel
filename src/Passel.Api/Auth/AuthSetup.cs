using System.Globalization;
using System.Security.Claims;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using Passel.Api.Ids;

namespace Passel.Api.Auth;

/// <summary>
///     Sign-in: Passel's access tokens as <c>Authorization: Bearer</c>, and the development scheme, which only
///     Development accepts. A policy scheme picks one by the header, so every endpoint takes either.
/// </summary>
public static class AuthSetup
{
    /// <summary>The default scheme, which forwards to <see cref="JwtBearerDefaults.AuthenticationScheme" /> or Dev.</summary>
    public const string SchemeName = "Passel";

    /// <summary>The claim that holds when the access token expires, in Unix milliseconds.</summary>
    public const string ExpiresClaim = "passel:expires";

    /// <summary>The claim that holds the caller's installation's session id, as <c>N</c>-format hex.</summary>
    public const string SessionIdClaim = "passel:session-id";

    /// <param name="serving">
    ///     False for a command such as <c>db-migrate</c>, which serves no request and so needs no signing key.
    /// </param>
    public static void AddPasselAuthentication(this WebApplicationBuilder builder, bool serving)
    {
        var options = builder.Configuration.GetSection(AuthOptions.SectionName).Get<AuthOptions>() ?? new();
        var isDevelopment = builder.Environment.IsDevelopment();

        // Outside Development a missing key stops the API here, before it serves anything: never run without auth
        var key = options.SigningKey is { Length: > 0 } configured
            ? AccessTokens.ParseKey(configured)
            : isDevelopment || !serving
                ? AccessTokens.RandomKey()
                : throw new InvalidOperationException(
                    $"{AuthOptions.SectionName}:{nameof(AuthOptions.SigningKey)} is not set: it is a secret outside " +
                    "Development (docs/deploying.md)");

        if (serving && !isDevelopment && options.Google.ClientIds is not { Length: > 0 })
            throw new InvalidOperationException(
                $"{AuthOptions.SectionName}:Google:{nameof(GoogleOptions.ClientIds)} is not set: name the web, " +
                "extension and Android client ids");

        builder.Services.AddSingleton(sp =>
            new AccessTokens(key, options.AccessTokenLifetime, sp.GetRequiredService<TimeProvider>()));

        builder.Services.AddSingleton(sp => new Installations(sp.GetRequiredService<Npgsql.NpgsqlDataSource>(),
            sp.GetRequiredService<TimeProvider>(),
            options.RefreshTokenLifetime,
            sp.GetRequiredService<ILogger<Installations>>()));

        // One client for the life of the process, owned and disposed by GoogleIdTokens. Its connections are recycled
        // now and then, to follow Google's DNS.
        // Development may fetch the keys over http, from a test's own issuer
        builder.Services.AddSingleton(sp => new GoogleIdTokens(options.Google,
            new HttpClient(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(15) })
            {
                Timeout = TimeSpan.FromSeconds(30),
            },
            isDevelopment,
            sp.GetRequiredService<ILogger<GoogleIdTokens>>()));

        builder.Services
            .AddAuthentication(SchemeName)
            .AddPolicyScheme(SchemeName, null, policy =>
            {
                // Bearer always; the development scheme only in Development. Elsewhere anything else goes to Bearer,
                // which refuses it, so a 401 names the scheme production takes
                policy.ForwardDefaultSelector = context =>
                    isDevelopment && !IsBearer(context.Request.Headers.Authorization.ToString())
                        ? DevAuthenticationHandler.SchemeName
                        : JwtBearerDefaults.AuthenticationScheme;
            })
            .AddScheme<AuthenticationSchemeOptions, DevAuthenticationHandler>(DevAuthenticationHandler.SchemeName, null)
            .AddJwtBearer(bearer =>
            {
                bearer.MapInboundClaims = false;
                bearer.RequireHttpsMetadata = false;
                bearer.TokenValidationParameters = new()
                {
                    ValidIssuer = AccessTokens.Issuer,
                    ValidAudience = AccessTokens.Audience,
                    IssuerSigningKey = key,
                    ValidAlgorithms = [AccessTokens.Algorithm],
                    RequireExpirationTime = true,
                    RequireSignedTokens = true,
                    // Only this API makes and checks them, on one clock
                    ClockSkew = TimeSpan.Zero,
                };

                bearer.Events = new() { OnTokenValidated = OnTokenValidated };
            });
    }

    private static bool IsBearer(string authorization) =>
        authorization.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    ///     A token that checks out still needs its installation: one signed out, reused or expired refuses its access
    ///     tokens at once, rather than when they expire.
    /// </summary>
    private static async Task OnTokenValidated(TokenValidatedContext context)
    {
        var services = context.HttpContext.RequestServices;
        var token = context.SecurityToken as JsonWebToken;

        if (context.Principal?.Identity is not ClaimsIdentity identity ||
            token is null ||
            !services.GetRequiredService<PublicIds>().TryDecode(token.Subject, out var userId) ||
            !token.TryGetPayloadValue<string>(AccessTokens.SessionClaim, out var sid) ||
            !Guid.TryParseExact(sid, "N", out var sessionId) ||
            !await services.GetRequiredService<Installations>()
                .IsActive(sessionId, userId, context.HttpContext.RequestAborted))
        {
            context.Fail("The access token's installation is signed out");

            return;
        }

        identity.AddClaim(new(DevAuthenticationHandler.UserIdClaim, userId.ToString()));
        identity.AddClaim(new(SessionIdClaim, sessionId.ToString("N")));
        identity.AddClaim(new(ExpiresClaim,
            new DateTimeOffset(token.ValidTo, TimeSpan.Zero).ToUnixTimeMilliseconds().ToString(CultureInfo.InvariantCulture)));
    }
}
