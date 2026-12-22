using System.Net;
using Marten;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.AspNetCore.Server.Kestrel.Core.Features;
using Microsoft.Extensions.Options;
using Microsoft.Net.Http.Headers;
using Passel.Api.Auth;
using Passel.Api.Ids;
using Passel.Api.Items;
using Passel.Api.Limits;
using Passel.Api.Users;

namespace Passel.Api.Files;

/// <summary>The <c>Upload</c> schema of the contract: a finished upload, to be named by a send.</summary>
public sealed record UploadResponse(string Id, long Size, string MediaType);

/// <summary>
///     Uploading a file's bytes, and downloading a sent file's, its thumbnail, or all of the files at once (decision 0019).
/// </summary>
public static partial class FileEndpoints
{
    /// <summary>
    ///     The slowest an upload may be on average once its first minute is over: Kestrel's own rate, but a phone that
    ///     loses its signal for a few seconds at the start keeps its upload.
    /// </summary>
    private static readonly MinDataRate SlowestUpload = new(bytesPerSecond: 240, gracePeriod: TimeSpan.FromMinutes(1));

    public static void MapFileEndpoints(this IEndpointRouteBuilder app)
    {
        // Only here is a request's body let past Kestrel's 30 MB. Kestrel's limit counts a chunked body's framing too, and
        // would refuse a file just under the largest size, so FileUploads counts the file's own bytes instead
        app.MapPost("/api/uploads", Upload).WithName("uploadFile").WithTags("Files")
            .WithMetadata(new DisableRequestSizeLimitAttribute());

        app.MapGet("/api/items/{id}/file", Download).WithName("downloadFile").WithTags("Files");
        app.MapGet("/api/items/{id}/thumbnail", Thumbnail).WithName("getThumbnail").WithTags("Files");

        // The export's second half, after the items in MeEndpoints
        app.MapGet("/api/me/export/files", Export).WithName("exportFiles").WithTags("Me");
    }

    /// <summary>
    ///     Stores the request's body, whatever its <c>Content-Type</c>, as a file that isn't sent yet. The name comes with
    ///     the send, in its JSON, so that it is never in a URL or a header that something on the way might log.
    /// </summary>
    private static async Task<IResult> Upload(
        HttpContext context,
        FileUploads uploads,
        UploadLimiter limiter,
        ItemLimit itemLimit,
        PublicIds ids,
        IOptions<FileStoreOptions> options,
        CancellationToken cancellationToken)
    {
        var userId = context.User.UserId();

        // Before the body is read, as for a send
        if (!limiter.TryAcquire(userId, out var retryAfter))
            return TooManyRequests.Problem(context, retryAfter,
                $"At most {limiter.Limit} uploads a minute. Try again after Retry-After seconds.");

        // Its send would be refused, so nobody uploads 100 MB for nothing. The send still decides
        if (await itemLimit.IsReached(userId, cancellationToken))
            return itemLimit.Problem();

        // HTTP/2, which only a development client can speak to the API, has no rate to set for one request
        if (HttpProtocol.IsHttp11(context.Request.Protocol) &&
            context.Features.Get<IHttpMinRequestBodyDataRateFeature>() is { } rate)
            rate.MinDataRate = SlowestUpload;

        var (file, failure) = await uploads.Receive(userId, context.Request.BodyReader, context.Request.ContentLength,
            cancellationToken);

        return failure is { } reason
            ? FileProblems.For(reason, options.Value)
            : TypedResults.Json(new UploadResponse(ids.Encode(file!.Id), file.Size, file.MediaType),
                statusCode: (int)HttpStatusCode.Created);
    }

    /// <summary>A sent file's bytes, whole or in part, for its owner only.</summary>
    private static async Task<IResult> Download(
        string id,
        HttpContext context,
        IQuerySession session,
        FileStorage storage,
        PublicIds ids,
        ILoggerFactory loggers,
        CancellationToken cancellationToken)
    {
        if (await ItemEndpoints.FindOwnItem(id, context, session, ids, cancellationToken) is not
            { FileId: { } fileId } item)
            return ItemEndpoints.NotFound();

        if (storage.OpenRead(fileId) is not { } content)
        {
            // Deleted just now, or lost: a database restored without its files, say
            if (await ItemEndpoints.FindOwnItem(id, context, session, ids, cancellationToken) is not null)
                LogMissing(loggers.CreateLogger(typeof(FileEndpoints).FullName!), fileId);

            return ItemEndpoints.NotFound();
        }

        SetDownloadHeaders(context.Response.Headers);

        // The framework answers ranges, and writes the name both plainly and encoded (RFC 6266). The bytes of an item
        // never change, so its id is a strong tag, which lets a download that broke off go on where it stopped
        return TypedResults.Stream(content, item.MediaType, item.Name, item.CreatedAt,
            new EntityTagHeaderValue($"\"{id}\""), enableRangeProcessing: true);
    }

    /// <summary>A small picture of a sent image, for its owner only, or 404 when there is none.</summary>
    private static async Task<IResult> Thumbnail(
        string id,
        HttpContext context,
        IQuerySession session,
        Thumbnails thumbnails,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        if (await ItemEndpoints.FindOwnItem(id, context, session, ids, cancellationToken) is not
                { FileId: { } fileId, MediaType: var mediaType } || !Thumbnails.MayHave(mediaType))
            return ItemEndpoints.NotFound();

        var (image, busy) = await thumbnails.Get(context.User.UserId(), fileId, cancellationToken);

        if (busy)
            return TooManyRequests.Problem(context, Thumbnails.RetryAfter,
                "Too many thumbnails are being made for you already. Try again after Retry-After seconds.");

        if (image is null)
            return ItemEndpoints.NotFound();

        SetDownloadHeaders(context.Response.Headers);

        return TypedResults.Bytes(image, Thumbnails.MediaType);
    }

    /// <summary>
    ///     Every file the caller has sent, as one zip, streamed as it is made. Whatever goes wrong once it has begun
    ///     breaks the connection off, so that a client never takes part of an export for all of it.
    /// </summary>
    private static async Task<IResult> Export(
        HttpContext context,
        UserAccounts users,
        FileExports exports,
        ExportsInProgress inProgress,
        TimeProvider time,
        CancellationToken cancellationToken)
    {
        var userId = context.User.UserId();
        using var place = inProgress.TryStart(userId);

        if (place is null)
            return TooManyRequests.Problem(context, ExportsInProgress.RetryAfter,
                "Your files are being exported already. Try again when that export is done.");

        // As for the export of the items: an account deleted just now has no files, but that isn't the answer
        if (await users.Find(userId, cancellationToken) is null)
            return TypedResults.Unauthorized();

        var export = await exports.Prepare(userId, cancellationToken);
        var response = context.Response;
        SetDownloadHeaders(response.Headers);

        if (export is null)
            return TypedResults.NoContent();

        response.ContentType = "application/zip";
        response.ContentLength = export.Length;
        response.Headers.ContentDisposition =
            $"attachment; filename=\"passel-files-{time.GetUtcNow().UtcDateTime:yyyy-MM-dd}.zip\"";

        // The headers go at once, so the client knows the length while the first file is still being read
        await response.Body.FlushAsync(cancellationToken);

        if (!await exports.Write(export, response.Body, cancellationToken))
            context.Abort();

        return TypedResults.Empty;
    }

    /// <summary>What someone sent is never run as a page of Passel's, even if a browser is brought to open it, nor kept.</summary>
    private static void SetDownloadHeaders(IHeaderDictionary headers)
    {
        headers.ContentSecurityPolicy = "sandbox";
        headers.XContentTypeOptions = "nosniff";
        headers.CacheControl = "no-store";
    }

    [LoggerMessage(LogLevel.Error, "The bytes of file {FileId} are missing: its item is still there")]
    private static partial void LogMissing(ILogger logger, Guid fileId);
}
