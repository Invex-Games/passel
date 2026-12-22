using System.Text;
using Microsoft.Extensions.Options;
using Passel.Api.Ids;

namespace Passel.Api.Files;

/// <summary>What an export holds, settled before its first byte.</summary>
/// <param name="Files">The files, newest first. All of their bytes were there.</param>
/// <param name="Missing">The items whose bytes are lost, by their public ids.</param>
/// <param name="Length">The zip's length in bytes.</param>
public sealed record FileExport(IReadOnlyList<SentFile> Files, IReadOnlyList<string> Missing, long Length);

/// <summary>
///     All of a user's sent files as one zip (decisions 0010 and 0019), each named by its item's public id. It is written
///     as it is sent: neither the zip nor a file is ever in memory whole, or on the disk a second time.
/// </summary>
/// <remarks>
///     Its length is promised before its first byte, so from there on it is either sent whole or broken off: a file that
///     goes meanwhile can't be left out any more. Holding every file open from the start would keep them all, but one
///     user can have more small files than a process can have open.
/// </remarks>
public sealed partial class FileExports(
    StoredFiles files,
    FileStorage storage,
    PublicIds ids,
    IOptions<FileStoreOptions> options,
    TimeProvider time,
    ILogger<FileExports> logger)
{
    /// <summary>The entry that lists the files whose bytes are lost. No id has a dot, so no file has this name.</summary>
    public const string MissingName = "missing.txt";

    private readonly TimeSpan _idleTimeout = options.Value.IdleTimeout;

    /// <summary>What an export would hold now, or null when the user has no files.</summary>
    public async Task<FileExport?> Prepare(Guid userId, CancellationToken cancellationToken)
    {
        var whole = new List<SentFile>();
        var absent = new List<SentFile>();

        foreach (var file in await files.Sent(userId, cancellationToken))
            (storage.Length(file.Id) == file.Size ? whole : absent).Add(file);

        var missing = new List<string>();

        if (absent.Count > 0)
        {
            // One deleted since it was listed is no longer the user's to have. The rest are lost: a database restored
            // without its files, say. Breaking off for those would break every export this user ever makes
            var recorded = await files.Existing([.. absent.Select(f => f.Id)], cancellationToken);

            foreach (var file in absent.Where(f => recorded.Contains(f.Id)))
            {
                LogMissing(file.Id);
                missing.Add(ids.Encode(file.ItemId));
            }
        }

        if (whole.Count == 0 && missing.Count == 0)
            return null;

        var entries = whole.Select(f => (ids.Encode(f.ItemId), f.Size));

        if (missing.Count > 0)
            entries = entries.Append((MissingName, MissingText(missing).Length));

        return new(whole, missing, StoredZip.Length(entries));
    }

    /// <summary>
    ///     Writes the zip, or answers false when it can't be whole: the caller must then break the response off, so that
    ///     the client sees it.
    /// </summary>
    public async Task<bool> Write(FileExport export, Stream output, CancellationToken cancellationToken)
    {
        using var stalled = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);

        var zip = new StoredZip(async bytes =>
        {
            // The server's own limit is on the average since the start, so after a quick start it would let a client
            // that stopped reading keep the user's place for days
            stalled.CancelAfter(_idleTimeout);
            await output.WriteAsync(bytes, stalled.Token);

            // Not while the disk is read
            stalled.CancelAfter(Timeout.InfiniteTimeSpan);
        });

        try
        {
            foreach (var file in export.Files)
            {
                await using var content = storage.OpenRead(file.Id);

                if (content is null)
                {
                    // Deleted since the export began, or its whole account was
                    if ((await files.Existing([file.Id], cancellationToken)).Count > 0)
                        LogMissing(file.Id);
                    else
                        LogDeleted();

                    return false;
                }

                await zip.Add(ids.Encode(file.ItemId), file.CreatedAt, content, file.Size, cancellationToken);
            }

            if (export.Missing.Count > 0)
            {
                var text = MissingText(export.Missing);
                await zip.Add(MissingName, time.GetUtcNow(), new MemoryStream(text), text.Length, cancellationToken);
            }

            await zip.Finish();

            return true;
        }
        // The client left, or stopped reading
        catch (OperationCanceledException) when (stalled.IsCancellationRequested)
        {
            return false;
        }
        // Too late for an answer: the response has begun
        catch (Exception ex)
        {
            LogFailed(ex);

            return false;
        }
    }

    private static byte[] MissingText(IReadOnlyList<string> missing) => Encoding.ASCII.GetBytes(
        "Passel has lost the contents of these files, so they are not in this zip.\r\n" +
        "Each line is the id of an item, as in the export of your items.\r\n\r\n" +
        string.Concat(missing.Select(id => $"{id}\r\n")));

    // The same words as a download's, which docs/monitoring.md explains
    [LoggerMessage(LogLevel.Error, "The bytes of file {FileId} are missing: its item is still there")]
    private partial void LogMissing(Guid fileId);

    [LoggerMessage(LogLevel.Information, "Broke off an export of files: one of them was deleted meanwhile")]
    private partial void LogDeleted();

    [LoggerMessage(LogLevel.Error, "An export of files failed part-way")]
    private partial void LogFailed(Exception exception);
}
