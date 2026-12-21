using System.Security.Claims;
using System.Text.Encodings.Web;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Authentication;
using Microsoft.Extensions.Options;
using Passel.Api.Users;

namespace Passel.Api.Auth;

/// <summary>
///     The development sign-in, <c>Authorization: Dev &lt;user&gt;</c> or <c>Dev &lt;user&gt; &lt;device&gt;</c>. It
///     accepts requests only when the environment is Development; anywhere else every request fails and gets 401. The
///     scheme is registered in every environment so that the 401 comes from it, rather than from having no scheme at
///     all.
/// </summary>
/// <remarks>
///     With a device, the request is signed in as that device's installation, which is created on first use, so a
///     debug build can describe itself, set a push token and be pushed to. Without one it has no installation, and
///     so no device of its own.
/// </remarks>
public sealed partial class DevAuthenticationHandler(
    IOptionsMonitor<AuthenticationSchemeOptions> options,
    ILoggerFactory loggerFactory,
    UrlEncoder encoder,
    IHostEnvironment environment,
    UserAccounts users,
    Installations installations)
    : AuthenticationHandler<AuthenticationSchemeOptions>(options, loggerFactory, encoder)
{
    public const string SchemeName = "Dev";

    /// <summary>The claim that holds the user's Guid, which the Bearer scheme sets too.</summary>
    public const string UserIdClaim = "passel:user-id";

    protected override async Task<AuthenticateResult> HandleAuthenticateAsync()
    {
        if (!environment.IsDevelopment())
            return AuthenticateResult.Fail("The development sign-in is accepted only in Development");

        var header = Request.Headers.Authorization;

        if (header.Count != 1 || header[0] is not { } value)
            return AuthenticateResult.NoResult();

        // The scheme name is case-insensitive (RFC 9110); the user name is not
        if (value.Length <= SchemeName.Length + 1 ||
            !value.StartsWith(SchemeName + " ", StringComparison.OrdinalIgnoreCase))
            return AuthenticateResult.NoResult();

        // The user, and optionally one space and a device
        var parts = value[(SchemeName.Length + 1)..].Split(' ');

        if (parts.Length > 2 || !parts.All(UserName().IsMatch))
            return AuthenticateResult.Fail("The development user or device name breaks the rules");

        var name = parts[0];
        var user = await users.FindOrCreateDevUser(name, Context.RequestAborted);

        var identity = new ClaimsIdentity([
                new(UserIdClaim, user.Id.ToString()),
                new(ClaimTypes.Name, name),
            ],
            SchemeName);

        if (parts.Length == 2)
        {
            if (await installations.EnsureDevInstallation(user.Id, parts[1], Context.RequestAborted) is not { } sessionId)
                return AuthenticateResult.Fail("The development user's account was deleted");

            identity.AddClaim(new(AuthSetup.SessionIdClaim, sessionId.ToString("N")));
        }

        return AuthenticateResult.Success(new(new(identity), SchemeName));
    }

    protected override Task HandleChallengeAsync(AuthenticationProperties properties)
    {
        Response.StatusCode = StatusCodes.Status401Unauthorized;
        Response.Headers.WWWAuthenticate = SchemeName;

        return Task.CompletedTask;
    }

    [GeneratedRegex(@"\A[A-Za-z0-9._-]{1,64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex UserName();
}

public static class ClaimsPrincipalExtensions
{
    /// <summary>The signed-in user's Guid. Only called on endpoints that require a signed-in user.</summary>
    public static Guid UserId(this ClaimsPrincipal principal) =>
        Guid.Parse(principal.FindFirstValue(DevAuthenticationHandler.UserIdClaim)!);

    /// <summary>
    ///     The session id of the caller's installation, or null for the development scheme without a device, which
    ///     signs in no installation.
    /// </summary>
    public static Guid? SessionId(this ClaimsPrincipal principal) =>
        principal.FindFirstValue(AuthSetup.SessionIdClaim) is { } value ? Guid.ParseExact(value, "N") : null;

    /// <summary>When the caller's access token expires, or null for the development scheme, which has none.</summary>
    public static DateTimeOffset? AccessTokenExpiresAt(this ClaimsPrincipal principal) =>
        principal.FindFirstValue(AuthSetup.ExpiresClaim) is { } value
            ? DateTimeOffset.FromUnixTimeMilliseconds(long.Parse(value, System.Globalization.CultureInfo.InvariantCulture))
            : null;
}
