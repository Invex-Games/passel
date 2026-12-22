using System.Buffers;
using System.IO.Pipelines;
using Microsoft.Extensions.Options;
using Passel.Api.Ids;

namespace Passel.Api.Files;

/// <summary>Why an upload was refused or given up. Nothing of it is kept.</summary>
public enum UploadFailure
{
    /// <summary>Over <see cref="FileStoreOptions.MaxFileBytes" />.</summary>
    TooLarge,

    /// <summary>The user's files would add up to more than <see cref="FileStoreOptions.MaxUserBytes" />.</summary>
    QuotaFull,

    /// <summary>The disk would be left with less than <see cref="FileStoreOptions.MinFreeBytes" />.</summary>
    DiskLow,

    /// <summary>No byte came for <see cref="FileStoreOptions.IdleTimeout" />, or too few for the server's minimum rate.</summary>
    Stalled,

    /// <summary>The connection closed, or its framing broke, before the end of the body.</summary>
    Broken,

    /// <summary>The account was deleted while the upload ran.</summary>
    AccountGone,
}

/// <summary>
///     Receives an upload: streams the request's body to disk, holds it to both limits and to the disk's free space as it
///     arrives, and records it once it is whole (decision 0019).
/// </summary>
/// <remarks>
///     The declared length, when there is one, only refuses an upload sooner: what counts is the bytes that arrive. The
///     whole file is never in memory.
/// </remarks>
public sealed class FileUploads(
    FileStorage storage,
    StoredFiles files,
    UploadsInProgress inProgress,
    DiskSpace diskSpace,
    IdGenerator idGenerator,
    IOptions<FileStoreOptions> options)
{
    private readonly FileStoreOptions _options = options.Value;

    /// <summary>Stores the body as a file of the user's, not sent yet, or says why not.</summary>
    /// <param name="declared">The body's length as the client gave it, or null.</param>
    /// <exception cref="OperationCanceledException">The client left. Nothing is kept.</exception>
    public async Task<(StoredFile? File, UploadFailure? Failure)> Receive(Guid userId, PipeReader body, long? declared,
        CancellationToken cancellationToken)
    {
        if (declared > _options.MaxFileBytes)
            return (null, UploadFailure.TooLarge);

        var room = _options.MaxUserBytes - await files.Used(userId, cancellationToken);
        using var upload = inProgress.Start(userId, room);

        if (!upload.TryReserve(declared ?? 0))
            return (null, UploadFailure.QuotaFull);

        using var disk = diskSpace.Start();

        if (!disk.TryTake(declared ?? 0))
            return (null, UploadFailure.DiskLow);

        var (id, _) = idGenerator.Next();
        var kept = false;

        try
        {
            await using var temp = storage.CreateTemp(id);
            var (size, mediaType, failure) = await Write(body, temp, upload, disk, declared is not null, cancellationToken);

            if (failure is not null)
                return (null, failure);

            await storage.Keep(id, temp);
            kept = true;

            // Given back before the row takes its place, never both at once: that would refuse another upload that fits
            upload.Dispose();

            // If this throws, the row may have been written all the same, so the bytes stay: with no row, the sweep
            // deletes them
            var file = new StoredFile(id, size, mediaType!);
            var outcome = await files.Add(userId, file);

            if (outcome == AddOutcome.Added)
                return (file, null);

            storage.Delete(id);

            return (null, outcome == AddOutcome.QuotaFull ? UploadFailure.QuotaFull : UploadFailure.AccountGone);
        }
        finally
        {
            // After the stream above is closed, however this ends
            if (!kept)
                storage.DeleteTemp(id);
        }
    }

    private async Task<(long Size, string? MediaType, UploadFailure? Failure)> Write(PipeReader body, FileStream temp,
        UploadsInProgress.Upload upload, DiskSpace.Upload disk, bool declared, CancellationToken cancellationToken)
    {
        // Ends the read, and leaves the reader fit for the server to deal with the rest of the body. Cancelling the read
        // with a token doesn't, and the server logs an error
        using var idle = new CancellationTokenSource();
        await using var onIdle = idle.Token.Register(body.CancelPendingRead);

        var head = new byte[MediaTypes.HeadBytes];
        var headLength = 0;
        long size = 0;

        while (true)
        {
            ReadResult read;
            idle.CancelAfter(_options.IdleTimeout);

            try
            {
                read = await body.ReadAsync(cancellationToken);
            }
            // The server's own refusals: too slow, or cut short
            catch (BadHttpRequestException ex)
            {
                return (0, null, ex.StatusCode == StatusCodes.Status408RequestTimeout
                    ? UploadFailure.Stalled
                    : UploadFailure.Broken);
            }
            // The connection was reset
            catch (IOException)
            {
                return (0, null, UploadFailure.Broken);
            }

            // Not while the disk writes
            idle.CancelAfter(Timeout.InfiniteTimeSpan);

            try
            {
                if (read.IsCanceled)
                    return (0, null, UploadFailure.Stalled);

                var arrived = read.Buffer.Length;
                size += arrived;

                if (size > _options.MaxFileBytes)
                    return (0, null, UploadFailure.TooLarge);

                if (!upload.TryReserve(size))
                    return (0, null, UploadFailure.QuotaFull);

                // A declared length was counted before the first byte
                if (!disk.TryTake(declared ? 0 : arrived))
                    return (0, null, UploadFailure.DiskLow);

                if (headLength < head.Length)
                {
                    var part = read.Buffer.Slice(0, Math.Min(read.Buffer.Length, head.Length - headLength));
                    part.CopyTo(head.AsSpan(headLength));
                    headLength += (int)part.Length;
                }

                foreach (var segment in read.Buffer)
                    await temp.WriteAsync(segment, cancellationToken);

                disk.Written(arrived);

                if (read.IsCompleted)
                    return (size, MediaTypes.Sniff(head.AsSpan(0, headLength)), null);
            }
            finally
            {
                body.AdvanceTo(read.Buffer.End);
            }
        }
    }
}
