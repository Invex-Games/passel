using Microsoft.AspNetCore.Mvc;
using Passel.Api.Ids;
using Passel.Api.Users;

namespace Passel.Api.Auth;

/// <summary>The <c>GoogleSignInRequest</c> schema of the contract.</summary>
public sealed record GoogleSignInRequest(string? IdToken, string? Nonce);

/// <summary>The <c>RefreshRequest</c> schema, the body of both refresh and sign-out.</summary>
public sealed record RefreshRequest(string? RefreshToken);

/// <summary>The <c>Tokens</c> schema: Passel's own tokens and the user they are for.</summary>
public sealed record TokenResponse(string AccessToken, int ExpiresIn, string RefreshToken, UserResponse User);

/// <summary>
///     <c>/api/auth</c>: exchanging a Google ID token for Passel's own tokens, refreshing them, and signing out. All
///     three are anonymous: they carry their own credentials in the body.
/// </summary>
public static class AuthEndpoints
{
    /// <summary>The largest request body: 16 KB. A Google ID token is about 1 KB.</summary>
    public const long MaxRequestBodyBytes = 16 * 1024;

    /// <summary>The longest ID token accepted, well past Google's.</summary>
    private const int MaxIdTokenLength = 8 * 1024;

    /// <summary>The longest nonce accepted.</summary>
    private const int MaxNonceLength = 256;

    public static void MapAuthEndpoints(this IEndpointRouteBuilder app)
    {
        var auth = app.MapGroup("/api/auth")
            .WithTags("Auth")
            .AllowAnonymous()
            .WithMetadata(new RequestSizeLimitAttribute(MaxRequestBodyBytes))
            // Tokens are never cached (RFC 6749, section 5.1)
            .AddEndpointFilter(async (context, next) =>
            {
                context.HttpContext.Response.Headers.CacheControl = "no-store";

                return await next(context);
            });

        auth.MapPost("google", SignInWithGoogle).WithName("signInWithGoogle");
        auth.MapPost("refresh", Refresh).WithName("refreshTokens");
        auth.MapPost("sign-out", SignOut).WithName("signOut");
    }

    private static async Task<IResult> SignInWithGoogle(
        GoogleSignInRequest request,
        GoogleIdTokens google,
        UserAccounts users,
        Installations installations,
        AccessTokens accessTokens,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        var errors = new Dictionary<string, string[]>();

        if (string.IsNullOrWhiteSpace(request.IdToken) || request.IdToken.Length > MaxIdTokenLength)
            errors["idToken"] = ["The Google ID token is required."];

        if (string.IsNullOrWhiteSpace(request.Nonce) || request.Nonce.Length > MaxNonceLength)
            errors["nonce"] = [$"The nonce is required, and at most {MaxNonceLength} characters."];

        if (errors.Count > 0)
            return TypedResults.ValidationProblem(errors);

        if (await google.Validate(request.IdToken!, request.Nonce!, cancellationToken) is not { } identity)
            return Refused("Google sign-in was refused.");

        var user = await users.FindOrCreateSignedInUser(identity, cancellationToken);
        var (installationId, refreshToken) = await installations.Create(user.Id, cancellationToken);

        return Tokens(user, installationId, refreshToken, accessTokens, ids);
    }

    private static async Task<IResult> Refresh(
        RefreshRequest request,
        UserAccounts users,
        Installations installations,
        AccessTokens accessTokens,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrEmpty(request.RefreshToken))
            return TypedResults.ValidationProblem(new Dictionary<string, string[]>
            {
                ["refreshToken"] = ["The refresh token is required."],
            });

        if (await installations.Rotate(request.RefreshToken, cancellationToken) is not { } rotated)
            return Refused("The refresh token is not valid. Sign in again.");

        if (await users.Find(rotated.UserId, cancellationToken) is not { } user)
            return Refused("The account no longer exists.");

        return Tokens(user, rotated.InstallationId, rotated.RefreshToken, accessTokens, ids);
    }

    private static async Task<IResult> SignOut(
        RefreshRequest request,
        Installations installations,
        CancellationToken cancellationToken)
    {
        // Always 204, so a client can clear its tokens whatever state the server had them in
        await installations.Revoke(request.RefreshToken, cancellationToken);

        return TypedResults.NoContent();
    }

    private static IResult Tokens(UserDocument user, Guid installationId, string refreshToken,
        AccessTokens accessTokens, PublicIds ids)
    {
        var publicId = ids.Encode(user.Id);

        return TypedResults.Ok(new TokenResponse(accessTokens.Issue(publicId, installationId),
            (int)accessTokens.Lifetime.TotalSeconds,
            refreshToken,
            new(publicId, user.Name)));
    }

    private static IResult Refused(string detail) =>
        TypedResults.Problem(statusCode: StatusCodes.Status401Unauthorized, detail: detail);
}
