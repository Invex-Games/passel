using Microsoft.Extensions.Options;

namespace Passel.Api.Files;

/// <summary>
///     Deletes what nothing else will: the uploads that were never sent, and bytes with no row, which a crash, a failed
///     delete, or a release from before files that deleted an item or an account leaves behind (decision 0019). A file's
///     thumbnail goes with it, and one without its file goes too.
/// </summary>
/// <remarks>
///     It never touches an upload in progress. That one's bytes are in the temporary directory and written to at least
///     every <see cref="FileStoreOptions.IdleTimeout" />, or have just been moved into place to get their row, and only
///     bytes not written to for <see cref="OrphanAge" /> are looked at. Its row, once it has one, is as old as the end of
///     the upload.
/// </remarks>
public sealed partial class FileSweeper(
    FileStorage storage,
    StoredFiles files,
    IOptions<FileStoreOptions> options,
    TimeProvider time,
    ILogger<FileSweeper> logger) : BackgroundService
{
    /// <summary>How long bytes without a row are left alone.</summary>
    internal static readonly TimeSpan OrphanAge = TimeSpan.FromHours(1);

    /// <summary>
    ///     How long a file that no thumbnail could be made of is left at that. Another release may manage it, or a server
    ///     that isn't as busy.
    /// </summary>
    internal static readonly TimeSpan NoThumbnailLifetime = TimeSpan.FromDays(1);

    /// <summary>How many files are looked up at once.</summary>
    private const int BatchSize = 500;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(options.Value.SweepInterval, time);

        do
        {
            try
            {
                await Sweep(stoppingToken);
            }
            // Only the API's own stop ends the loop: anything else that gets out would stop the API
            catch (Exception ex) when (ex is not OperationCanceledException || !stoppingToken.IsCancellationRequested)
            {
                LogFailed(ex);
            }
        } while (await timer.WaitForNextTickAsync(stoppingToken));
    }

    /// <summary>One sweep.</summary>
    internal async Task Sweep(CancellationToken cancellationToken)
    {
        var now = time.GetUtcNow();
        var unsent = await files.DeleteUnsent(now - options.Value.UnsentLifetime, cancellationToken);
        var left = unsent.Count(id => !storage.Delete(id));
        var orphans = 0;

        foreach (var id in storage.TempsBefore(now - OrphanAge))
        {
            orphans++;
            left += storage.DeleteTemp(id) ? 0 : 1;
        }

        // The files are listed before their rows are looked up, and a deleted row never comes back, so one without a
        // row now has none for good
        foreach (var batch in storage.KeptBefore(now - OrphanAge).Chunk(BatchSize))
        {
            var existing = await files.Existing(batch, cancellationToken);

            foreach (var id in batch.Where(id => !existing.Contains(id)))
            {
                orphans++;
                left += storage.Delete(id) ? 0 : 1;
            }
        }

        // Nothing is lost if one isn't deleted now
        foreach (var id in storage.WithoutThumbnailBefore(now - NoThumbnailLifetime))
            storage.DeleteTemp(id);

        if (unsent.Count + orphans > 0)
            LogSwept(unsent.Count, orphans);

        // People were told these are gone, so someone must look
        if (left > 0)
            LogLeft(left);
    }

    [LoggerMessage(LogLevel.Information, "Deleted {Unsent} uploads that were never sent, and {Orphans} files that nothing refers to")]
    private partial void LogSwept(int unsent, int orphans);

    [LoggerMessage(LogLevel.Error, "Could not delete the bytes of {Count} files that nothing refers to")]
    private partial void LogLeft(int count);

    [LoggerMessage(LogLevel.Error, "The files' sweep failed; it runs again later")]
    private partial void LogFailed(Exception exception);
}
