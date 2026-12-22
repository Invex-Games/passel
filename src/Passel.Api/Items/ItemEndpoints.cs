using System.Text.Json;
using Marten;
using MartenSessionOptions = Marten.Services.SessionOptions;
using Microsoft.Extensions.Options;
using Microsoft.Net.Http.Headers;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Events;
using Passel.Api.Files;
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
        IDocumentStore store,
        NpgsqlDataSource dataSource,
        IdGenerator idGenerator,
        PublicIds ids,
        SendLimiter limiter,
        ItemLimit itemLimit,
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

        Guid? fileId = null;

        if (request is SendFileRequest { UploadId: var uploadId })
        {
            if (!ids.TryDecode(uploadId, out var decoded))
                return NoSuchUpload();

            fileId = decoded;
        }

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
            // The rest comes from its upload, below
            SendFileRequest file => new ItemDocument
            {
                Id = id,
                UserId = userId,
                Kind = ItemKinds.File,
                CreatedAt = createdAt,
                Name = file.Name,
            },
            _ => throw new InvalidOperationException($"Unexpected request {request!.GetType()}"),
        };

        switch (await StoreItem(item, fileId, itemLimit, store, dataSource, cancellationToken))
        {
            case StoreOutcome.NoSuchUpload:
                return NoSuchUpload();

            case StoreOutcome.TooManyItems:
                return itemLimit.Problem();

            // Deleted after this request was authenticated, so the caller is signed out
            case StoreOutcome.AccountGone:
                return TypedResults.Unauthorized();
        }

        var response = item.ToResponse(ids)!;

        // The sender's other Android devices, in the background: the send doesn't wait for FCM (decision 0018)
        push.Enqueue(new ItemCreatedPush(userId, context.User.SessionId(), response.Id, item.Kind));

        return TypedResults.Created($"/api/items/{response.Id}", response);
    }

    /// <summary>What became of an item to be stored. Only <see cref="Stored" /> changed anything.</summary>
    private enum StoreOutcome
    {
        Stored,

        /// <summary>
        ///     The user has no such upload waiting to be sent, whether it is another user's, was sent already, or is gone.
        /// </summary>
        NoSuchUpload,

        /// <summary>The user is at the <see cref="ItemLimit" />. A file's upload still waits to be sent.</summary>
        TooManyItems,

        AccountGone,
    }

    /// <summary>
    ///     Stores an item if the user has room for it, in one transaction, so that sends at once can't pass the limit
    ///     together. A file's item, whose upload is <paramref name="fileId" />, gets what the upload says of it and is given
    ///     the upload in the same transaction: an upload is sent once, however many sends name it.
    /// </summary>
    private static async Task<StoreOutcome> StoreItem(ItemDocument item, Guid? fileId, ItemLimit limit,
        IDocumentStore store, NpgsqlDataSource dataSource, CancellationToken cancellationToken)
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(cancellationToken);

        var room = await limit.Lock(item.UserId, transaction, cancellationToken);

        if (room == ItemRoom.AccountGone)
            return StoreOutcome.AccountGone;

        // The upload before the limit. A client that repeats a send whose answer was lost takes "no such upload" to mean
        // that the first one arrived, and that one may have taken the user's last place
        if (fileId is { } unsent)
        {
            if (await StoredFiles.LockUnsent(unsent, item.UserId, transaction, cancellationToken) is not { } file)
                return StoreOutcome.NoSuchUpload;

            item.FileId = file.Id;
            item.Size = file.Size;
            item.MediaType = file.MediaType;
        }

        if (room == ItemRoom.Full)
            return StoreOutcome.TooManyItems;

        await using var session = store.LightweightSession(
            MartenSessionOptions.ForTransaction(transaction, shouldAutoCommit: false));

        session.Insert(item);
        session.QueueNotification(new(ItemNotification.Created, item.UserId, item.Id));
        await session.SaveChangesAsync(cancellationToken);

        if (item.FileId is { } sent)
            await StoredFiles.SetItem(sent, item.Id, transaction, cancellationToken);

        await transaction.CommitAsync(cancellationToken);

        return StoreOutcome.Stored;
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
        FileStorage storage,
        PublicIds ids,
        PushQueue push,
        CancellationToken cancellationToken)
    {
        if (await FindOwnItem(id, context, session, ids, cancellationToken) is not { } item)
            return NotFound();

        // A hard delete: nothing of the item is kept
        session.Delete(item);
        session.QueueNotification(new(ItemNotification.Deleted, item.UserId, item.Id));
        await session.SaveChangesAsync(cancellationToken);

        // Its row went with the item (StoredFiles); the bytes go once that is certain
        if (item.FileId is { } fileId)
            storage.Delete(fileId);

        // The user's other Android devices, which may show a notification for it (decision 0018). In the background, as
        // for a send
        push.Enqueue(new ItemDeletedPush(item.UserId, context.User.SessionId(), ids.Encode(item.Id)));

        return TypedResults.NoContent();
    }

    /// <summary>The caller's item with this public id, or null when the id is malformed, missing or someone else's.</summary>
    internal static async Task<ItemDocument?> FindOwnItem(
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

    internal static IResult NotFound() => TypedResults.Problem(statusCode: StatusCodes.Status404NotFound);

    private static IResult NoSuchUpload() =>
        TypedResults.ValidationProblem(new Dictionary<string, string[]>
        {
            ["uploadId"] =
                ["There is no such upload waiting to be sent. If it wasn't sent already, upload the file again."],
        });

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
            detail: "The request body isn't a note, a link or a file in JSON.");
}
