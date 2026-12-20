using Passel.Api.Auth;
using Passel.Api.Ids;

namespace Passel.Api.Users;

/// <summary><c>GET /api/me</c>: the signed-in user.</summary>
public static class MeEndpoints
{
    public static void MapMeEndpoints(this IEndpointRouteBuilder app) =>
        app.MapGet("/api/me", GetMe).WithName("getMe").WithTags("Me");

    private static async Task<IResult> GetMe(
        HttpContext context,
        UserAccounts users,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        // An access token can outlive its user by up to its lifetime: then the caller is signed out
        if (await users.Find(context.User.UserId(), cancellationToken) is not { } user)
            return TypedResults.Unauthorized();

        return TypedResults.Ok(new UserResponse(ids.Encode(user.Id), user.Name));
    }
}
