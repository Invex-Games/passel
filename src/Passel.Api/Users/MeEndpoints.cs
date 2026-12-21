using System.Text.Json;
using Marten;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Options;
using Passel.Api.Auth;
using Passel.Api.Ids;
using Passel.Api.Items;
using JsonOptions = Microsoft.AspNetCore.Http.Json.JsonOptions;

namespace Passel.Api.Users;

/// <summary>The <c>DeleteAccountRequest</c> schema of the contract: the account to delete, which must be the caller's.</summary>
public sealed record DeleteAccountRequest(string? UserId);

/// <summary>
///     <c>/api/me</c>: the signed-in user, deleting their account, and exporting what they sent (decision 0010).
/// </summary>
public static class MeEndpoints
{
    /// <summary>The largest body of a deletion: 16 KB, as for <c>/api/auth</c>. It holds one id.</summary>
    public const long MaxDeleteBodyBytes = 16 * 1024;

    /// <summary>How many items the export writes between flushes, so a large export streams rather than piles up.</summary>
    private const int ItemsPerFlush = 100;

    public static void MapMeEndpoints(this IEndpointRouteBuilder app)
    {
        // Full paths rather than a group's empty pattern, which would make the route, as the request log names it,
        // /api/me/
        app.MapGet("/api/me", GetMe).WithName("getMe").WithTags("Me");
        app.MapDelete("/api/me", DeleteMe).WithName("deleteMe").WithTags("Me")
            .WithMetadata(new RequestSizeLimitAttribute(MaxDeleteBodyBytes));
        app.MapGet("/api/me/export", ExportMe).WithName("exportMe").WithTags("Me");
    }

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

    /// <summary>
    ///     Deletes the caller's account, at once. The body must name the account by its id, as <c>GET /api/me</c>
    ///     gives it: a request with no body, or one meant for another account (a client still holding a token from
    ///     before the user switched accounts, say), deletes nothing.
    /// </summary>
    private static async Task<IResult> DeleteMe(
        HttpContext context,
        AccountDeletion deletion,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        var (request, problem) = await AuthEndpoints.ReadBody<DeleteAccountRequest>(context.Request, cancellationToken);

        if (problem is not null)
            return problem;

        var userId = context.User.UserId();

        if (!ids.TryDecode(request.UserId, out var named) || named != userId)
            return TypedResults.ValidationProblem(new Dictionary<string, string[]>
            {
                ["userId"] = ["Name the signed-in user's id, as GET /api/me gives it, to delete the account."],
            });

        await deletion.Delete(userId, cancellationToken);

        return TypedResults.NoContent();
    }

    /// <summary>
    ///     Writes the caller's items as one JSON document, newest first, as they are read: a single query, streamed,
    ///     so the export is one consistent snapshot and never sits in memory whole.
    /// </summary>
    private static async Task ExportMe(
        HttpContext context,
        UserAccounts users,
        IQuerySession session,
        PublicIds ids,
        IOptions<JsonOptions> jsonOptions,
        TimeProvider time,
        CancellationToken cancellationToken)
    {
        if (await users.Find(context.User.UserId(), cancellationToken) is not { } user)
        {
            context.Response.StatusCode = StatusCodes.Status401Unauthorized;

            return;
        }

        var options = jsonOptions.Value.SerializerOptions;
        var exportedAt = time.GetUtcNow();
        var response = context.Response;

        response.StatusCode = StatusCodes.Status200OK;
        response.ContentType = "application/json; charset=utf-8";
        response.Headers.CacheControl = "no-store";
        response.Headers.ContentDisposition =
            $"attachment; filename=\"passel-export-{exportedAt.UtcDateTime:yyyy-MM-dd}.json\"";

        var body = response.BodyWriter;
        await using var writer = new Utf8JsonWriter(body);

        writer.WriteStartObject();
        writer.WritePropertyName("exportedAt");
        JsonSerializer.Serialize(writer, exportedAt, options);
        writer.WritePropertyName("user");
        JsonSerializer.Serialize(writer, new UserResponse(ids.Encode(user.Id), user.Name), options);
        writer.WriteStartArray("items");

        var written = 0;

        await foreach (var item in session.Query<ItemDocument>()
                           .Where(i => i.UserId == user.Id)
                           .OrderByDescending(i => i.Id)
                           .ToAsyncEnumerable(cancellationToken))
        {
            // A kind this version doesn't know is left out, as the feed leaves it out
            if (item.ToResponse(ids) is not { } entry)
                continue;

            JsonSerializer.Serialize<ItemResponse>(writer, entry, options);

            if (++written % ItemsPerFlush == 0)
            {
                await writer.FlushAsync(cancellationToken);
                await body.FlushAsync(cancellationToken);
            }
        }

        writer.WriteEndArray();
        writer.WriteEndObject();
        await writer.FlushAsync(cancellationToken);
        await body.FlushAsync(cancellationToken);
    }
}
