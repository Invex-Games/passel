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
        // The authentication handler just found or created the user, so it exists
        var user = await users.Find(context.User.UserId(), cancellationToken) ??
                   throw new InvalidOperationException("The signed-in user doesn't exist");

        return TypedResults.Ok(new UserResponse(ids.Encode(user.Id), user.Name));
    }
}
