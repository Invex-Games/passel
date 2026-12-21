using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Passel.Api.Ids;
using Passel.Api.Limits;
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

        auth.MapPost("google", SignInWithGoogle).WithName("signInWithGoogle")
            .AddEndpointFilter(Limited(AuthLimiter.SignIn));
        auth.MapPost("refresh", Refresh).WithName("refreshTokens")
            .AddEndpointFilter(Limited(AuthLimiter.Refresh));
        // Not limited: a refused sign-out would leave the refresh token working on the server, and an unknown token
        // costs one lookup by primary key
        auth.MapPost("sign-out", SignOut).WithName("signOut");
    }

    /// <summary>
    ///     Refuses the request with 429 once its client address has used up the endpoint's allowance, before the body
    ///     is read, so a refused request costs nothing. Every request let through counts, a failed sign-in or refresh too.
    /// </summary>
    private static Func<EndpointFilterInvocationContext, EndpointFilterDelegate, ValueTask<object?>> Limited(
        string endpoint) =>
        async (context, next) =>
        {
            var http = context.HttpContext;

            if (!http.RequestServices.GetRequiredService<AuthLimiter>().TryAcquire(endpoint, http, out var retryAfter))
                return TooManyRequests.Problem(http, retryAfter,
                    "Too many requests from this address. Try again after Retry-After seconds.");

            return await next(context);
        };

    private static async Task<IResult> SignInWithGoogle(
        HttpRequest http,
        GoogleIdTokens google,
        UserAccounts users,
        Installations installations,
        AccessTokens accessTokens,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        var (request, problem) = await ReadBody<GoogleSignInRequest>(http, cancellationToken);

        if (problem is not null)
            return problem;

        var errors = new Dictionary<string, string[]>();

        if (string.IsNullOrWhiteSpace(request.IdToken) || request.IdToken.Length > MaxIdTokenLength)
            errors["idToken"] = [$"The Google ID token is required, and at most {MaxIdTokenLength} characters."];

        if (string.IsNullOrWhiteSpace(request.Nonce) || request.Nonce.Length > MaxNonceLength)
            errors["nonce"] = [$"The nonce is required, and at most {MaxNonceLength} characters."];

        if (errors.Count > 0)
            return TypedResults.ValidationProblem(errors);

        if (await google.Validate(request.IdToken!, request.Nonce!, cancellationToken) is not { } identity)
            return Refused("Google sign-in was refused.");

        if (await users.FindOrCreateSignedInUser(identity, cancellationToken) is not { } user)
            return Full();

        // Null only when the account was deleted while this sign-in ran: signing in again creates a new one
        if (await installations.Create(user.Id, cancellationToken) is not { } installation)
            return Refused("The account no longer exists. Sign in again.");

        return Tokens(user, installation.SessionId, installation.RefreshToken, accessTokens, ids);
    }

    private static async Task<IResult> Refresh(
        HttpRequest http,
        UserAccounts users,
        Installations installations,
        AccessTokens accessTokens,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        var (request, problem) = await ReadBody<RefreshRequest>(http, cancellationToken);

        if (problem is not null)
            return problem;

        if (string.IsNullOrEmpty(request.RefreshToken))
            return TypedResults.ValidationProblem(new Dictionary<string, string[]>
            {
                ["refreshToken"] = ["The refresh token is required."],
            });

        if (await installations.Rotate(request.RefreshToken, cancellationToken) is not { } rotated)
            return Refused("The refresh token is not valid. Sign in again.");

        if (await users.Find(rotated.UserId, cancellationToken) is not { } user)
            return Refused("The account no longer exists.");

        return Tokens(user, rotated.SessionId, rotated.RefreshToken, accessTokens, ids);
    }

    private static async Task<IResult> SignOut(
        HttpRequest http,
        Installations installations,
        CancellationToken cancellationToken)
    {
        var (request, problem) = await ReadBody<RefreshRequest>(http, cancellationToken);

        if (problem is not null)
            return problem;

        // 204 for any token, so a client can clear its tokens whatever state the server had them in
        await installations.Revoke(request.RefreshToken, cancellationToken);

        return TypedResults.NoContent();
    }

    private static IResult Tokens(UserDocument user, Guid sessionId, string refreshToken,
        AccessTokens accessTokens, PublicIds ids)
    {
        var publicId = ids.Encode(user.Id);

        return TypedResults.Ok(new TokenResponse(accessTokens.Issue(publicId, sessionId),
            (int)accessTokens.Lifetime.TotalSeconds,
            refreshToken,
            new(publicId, user.Name)));
    }

    /// <summary>
    ///     Reads a JSON body. Read here rather than bound by the framework, whose answer to a body that isn't JSON is a
    ///     415 endpoint that the fallback policy turns into a 401 on these anonymous routes.
    /// </summary>
    internal static async Task<(T Body, IResult? Problem)> ReadBody<T>(HttpRequest request,
        CancellationToken cancellationToken) where T : class
    {
        if (!request.HasJsonContentType())
            return (null!, TypedResults.Problem(statusCode: StatusCodes.Status415UnsupportedMediaType));

        try
        {
            return await request.ReadFromJsonAsync<T>(cancellationToken) is { } body
                ? (body, null)
                : (null!, TypedResults.Problem(statusCode: StatusCodes.Status400BadRequest, detail: "The body is null."));
        }
        catch (JsonException)
        {
            return (null!, TypedResults.Problem(statusCode: StatusCodes.Status400BadRequest,
                detail: "The body is not valid JSON."));
        }
        // The server refused the body itself: over the size limit (413), or malformed framing (400)
        catch (BadHttpRequestException ex)
        {
            return (null!, TypedResults.Problem(statusCode: ex.StatusCode));
        }
    }

    /// <summary>The <c>type</c> of the problem that refuses a new account past the signup cap (decision 0006).</summary>
    public const string FullProblemType = "https://passel.link/problems/full";

    /// <summary>A new account past the signup cap: 403, which the clients show as the "Passel is full" page.</summary>
    private static IResult Full() =>
        TypedResults.Problem(statusCode: StatusCodes.Status403Forbidden, type: FullProblemType, title: "Passel is full",
            detail: "Passel has room for no more accounts, so it can't create one for this Google account.");

    private static IResult Refused(string detail) =>
        TypedResults.Problem(statusCode: StatusCodes.Status401Unauthorized, detail: detail);
}
