using System.Text.Json;
using Marten;
using Microsoft.Extensions.Options;
using Microsoft.Net.Http.Headers;
using Passel.Api.Auth;
using Passel.Api.Events;
using Passel.Api.Ids;
using Passel.Api.Limits;
using Passel.Api.Push;
using JsonOptions = Microsoft.AspNetCore.Http.Json.JsonOptions;

namespace Passel.Api.Items;

/// <summary>The item endpoints: the feed, sending, one item, and deleting.</summary>
public static class ItemEndpoints
{
    /// <summary>The largest request body: 1 MB.</summary>
    public const int MaxRequestBodyBytes = 1024 * 1024;

    public static void MapItemEndpoints(this IEndpointRouteBuilder app)
    {
        var items = app.MapGroup("/api/items").WithTags("Items");

        items.MapGet("", ListItems).WithName("listItems");
        items.MapPost("", SendItem).WithName("sendItem");
        items.MapGet("{id}", GetItem).WithName("getItem");
        items.MapDelete("{id}", DeleteItem).WithName("deleteItem");
    }

    private static async Task<IResult> ListItems(
        HttpContext context,
        IQuerySession session,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        var errors = new Dictionary<string, string[]>();
        var (limit, after) = Paging.Read(context.Request.Query, errors);

        if (errors.Count > 0)
            return TypedResults.ValidationProblem(errors);

        var userId = context.User.UserId();

        // Keyset paging on the (user_id, id) index. Version 7 Guids compare as uuids in creation order. One more
        // than the limit is read, to know whether there is a next page.
        var page = after is { } cursor
            ? await session.QueryAsync<ItemDocument>("where user_id = ? and id < ? order by id desc limit ?",
                cancellationToken,
                userId,
                cursor,
                limit + 1)
            : await session.QueryAsync<ItemDocument>("where user_id = ? order by id desc limit ?",
                cancellationToken,
                userId,
                limit + 1);

        var hasMore = page.Count > limit;
        var shown = page.Take(limit).ToList();

        return TypedResults.Ok(new ItemPageResponse(
            shown.Select(i => i.ToResponse(ids)).OfType<ItemResponse>().ToList(),
            hasMore
                ? Paging.EncodeCursor(shown[^1].Id)
                : null));
    }

    private static async Task<IResult> SendItem(
        HttpContext context,
        IDocumentSession session,
        IdGenerator idGenerator,
        PublicIds ids,
        SendLimiter limiter,
        PushQueue push,
        IOptions<JsonOptions> jsonOptions,
        CancellationToken cancellationToken)
    {
        var userId = context.User.UserId();

        // Before the body is read, so a refused send costs nothing; a send the API then refuses as invalid counts too
        if (!limiter.TryAcquire(userId, out var retryAfter))
            return TooManyRequests.Problem(context, retryAfter,
                $"At most {limiter.Limit} sends a minute. Try again after Retry-After seconds.");

        var (request, problem) = await ReadBody(context.Request, jsonOptions.Value.SerializerOptions,
            cancellationToken);

        if (problem is not null)
            return problem;

        var errors = SendItemValidation.Validate(request!);

        if (errors.Count > 0)
            return TypedResults.ValidationProblem(errors);

        var (id, createdAt) = idGenerator.Next();

        var item = request switch
        {
            SendNoteRequest note => new ItemDocument
            {
                Id = id,
                UserId = userId,
                Kind = ItemKinds.Note,
                CreatedAt = createdAt,
                Text = note.Text,
            },
            SendLinkRequest link => new ItemDocument
            {
                Id = id,
                UserId = userId,
                Kind = ItemKinds.Link,
                CreatedAt = createdAt,
                Url = link.Url,
                Title = link.Title,
            },
            _ => throw new InvalidOperationException($"Unexpected request {request!.GetType()}"),
        };

        session.Insert(item);
        session.QueueNotification(new(ItemNotification.Created, userId, id));

        try
        {
            await session.SaveChangesAsync(cancellationToken);
        }
        // The account was deleted after this request was authenticated: the foreign key refuses the item, and the
        // caller is signed out
        catch (Exception ex) when (IsForeignKeyViolation(ex))
        {
            return TypedResults.Unauthorized();
        }

        var response = item.ToResponse(ids)!;

        // The sender's other Android devices, in the background: the send doesn't wait for FCM (decision 0018)
        push.Enqueue(new(userId, context.User.SessionId(), response.Id, item.Kind));

        return TypedResults.Created($"/api/items/{response.Id}", response);
    }

    private static async Task<IResult> GetItem(
        string id,
        HttpContext context,
        IQuerySession session,
        PublicIds ids,
        CancellationToken cancellationToken) =>
        await FindOwnItem(id, context, session, ids, cancellationToken) is { } item &&
        item.ToResponse(ids) is { } response
            ? TypedResults.Ok(response)
            : NotFound();

    private static async Task<IResult> DeleteItem(
        string id,
        HttpContext context,
        IDocumentSession session,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        if (await FindOwnItem(id, context, session, ids, cancellationToken) is not { } item)
            return NotFound();

        // A hard delete: nothing of the item is kept
        session.Delete(item);
        session.QueueNotification(new(ItemNotification.Deleted, item.UserId, item.Id));
        await session.SaveChangesAsync(cancellationToken);

        return TypedResults.NoContent();
    }

    /// <summary>The caller's item with this public id, or null when the id is malformed, missing or someone else's.</summary>
    private static async Task<ItemDocument?> FindOwnItem(
        string publicId,
        HttpContext context,
        IQuerySession session,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        if (!ids.TryDecode(publicId, out var id))
            return null;

        var item = await session.LoadAsync<ItemDocument>(id, cancellationToken);

        return item?.UserId == context.User.UserId()
            ? item
            : null;
    }

    private static IResult NotFound() => TypedResults.Problem(statusCode: StatusCodes.Status404NotFound);

    private static bool IsForeignKeyViolation(Exception? ex)
    {
        for (; ex is not null; ex = ex.InnerException)
            if (ex is Npgsql.PostgresException { SqlState: Npgsql.PostgresErrorCodes.ForeignKeyViolation })
                return true;

        return false;
    }

    /// <summary>
    ///     Reads a send's body by hand, so each way it can be wrong gets the contract's status: 415 when it isn't
    ///     JSON, 413 when it is over 1 MB (whatever the server in front allows), and 400 when it can't be read.
    /// </summary>
    private static async Task<(SendItemRequest? Request, IResult? Problem)> ReadBody(
        HttpRequest request,
        JsonSerializerOptions options,
        CancellationToken cancellationToken)
    {
        if (!MediaTypeHeaderValue.TryParse(request.ContentType, out var contentType) ||
            !contentType.MediaType.Equals("application/json", StringComparison.OrdinalIgnoreCase) ||
            (contentType.Charset.HasValue &&
             !HeaderUtilities.RemoveQuotes(contentType.Charset).Equals("utf-8", StringComparison.OrdinalIgnoreCase)))
            return (null, TypedResults.Problem(statusCode: StatusCodes.Status415UnsupportedMediaType));

        if (request.ContentLength > MaxRequestBodyBytes)
            return (null, TooLarge());

        using var buffer = new MemoryStream();
        var chunk = new byte[16 * 1024];
        int read;

        try
        {
            while ((read = await request.Body.ReadAsync(chunk, cancellationToken)) > 0)
            {
                if (buffer.Length + read > MaxRequestBodyBytes)
                    return (null, TooLarge());

                buffer.Write(chunk, 0, read);
            }
        }
        // The server refused the body itself: malformed chunked framing (400), or its own size limit (413)
        catch (BadHttpRequestException ex)
        {
            return (null,
                ex.StatusCode == StatusCodes.Status413RequestEntityTooLarge
                    ? TooLarge()
                    : Unreadable());
        }

        try
        {
            return JsonSerializer.Deserialize<SendItemRequest>(buffer.GetBuffer().AsSpan(0, (int)buffer.Length),
                    options) is { } sendRequest
                ? (sendRequest, null)
                : (null, Unreadable());
        }
        // A missing or unknown kind, malformed JSON, or a value of the wrong type
        catch (Exception ex) when (ex is JsonException or NotSupportedException or InvalidOperationException)
        {
            return (null, Unreadable());
        }
    }

    private static IResult TooLarge() =>
        TypedResults.Problem(statusCode: StatusCodes.Status413RequestEntityTooLarge,
            title: "Content Too Large",
            type: "https://tools.ietf.org/html/rfc9110#section-15.5.14",
            detail: "The request body is larger than 1 MB.");

    private static IResult Unreadable() =>
        TypedResults.Problem(statusCode: StatusCodes.Status400BadRequest,
            detail: "The request body isn't a note or a link in JSON.");
}
