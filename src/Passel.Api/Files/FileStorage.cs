using System.Runtime.InteropServices;
using Microsoft.Extensions.Options;

namespace Passel.Api.Files;

/// <summary>
///     The files' bytes, on the server's disk (decision 0019): <c>{Root}/{id}</c> for a finished one, and
///     <c>{Root}/tmp/{id}</c> while it is being uploaded, then for its thumbnail. Names on disk are ids only, never
///     anything a client sent.
/// </summary>
/// <remarks>
///     <para>
///         A finished upload is flushed to disk and renamed into place before its row is written, and a file's row is
///         deleted before its bytes. So a crash can leave bytes with no row, which <see cref="FileSweeper" /> deletes,
///         but never a row with no bytes.
///     </para>
///     <para>
///         <c>tmp</c> holds what can be made or sent again. The release before thumbnails deletes any file there that
///         is over an hour old and named by an id, so after a rollback to it no thumbnail is left behind.
///     </para>
///     <para>Nothing touches the disk until the first use, since <c>db-migrate</c> runs without the volume.</para>
/// </remarks>
public sealed partial class FileStorage
{
    /// <summary>What a write or a read moves at a time.</summary>
    public const int BufferBytes = 64 * 1024;

    private readonly string _root;
    private readonly string _temp;
    private readonly ILogger<FileStorage> _logger;

    public FileStorage(IOptions<FileStoreOptions> options, IHostEnvironment environment, ILogger<FileStorage> logger)
    {
        if (options.Value.Root is not { Length: > 0 } root)
            throw new InvalidOperationException(
                $"{FileStoreOptions.SectionName}:{nameof(FileStoreOptions.Root)} is not set");

        // An absolute root stays as it is
        _root = Path.GetFullPath(Path.Combine(environment.ContentRootPath, root));
        _temp = Path.Combine(_root, "tmp");
        _logger = logger;
    }

    /// <summary>The free space on the files' disk that the API's user may use.</summary>
    public long FreeBytes()
    {
        Directory.CreateDirectory(_root);

        return new DriveInfo(_root).AvailableFreeSpace;
    }

    /// <summary>A new file to write an upload to, which isn't in place until <see cref="Keep" />.</summary>
    public FileStream CreateTemp(Guid id)
    {
        Directory.CreateDirectory(_temp);

        return new(TempPath(id), FileMode.CreateNew, FileAccess.Write, FileShare.None, BufferBytes,
            FileOptions.Asynchronous);
    }

    /// <summary>
    ///     Flushes the upload to disk, closes it and moves it into place, so that it is there whole or not at all, even
    ///     after a power cut.
    /// </summary>
    public async Task Keep(Guid id, FileStream upload)
    {
        await upload.FlushAsync(CancellationToken.None);
        RandomAccess.FlushToDisk(upload.SafeFileHandle);
        await upload.DisposeAsync();

        File.Move(TempPath(id), FinalPath(id));
        SyncDirectory(_root);
    }

    /// <summary>
    ///     Opens a file to read, or returns null when its bytes aren't there. A file deleted while it is read stays
    ///     readable to the end.
    /// </summary>
    public FileStream? OpenRead(Guid id)
    {
        try
        {
            // The result copies through its own buffer, so the stream needs none
            return new(FinalPath(id), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete, bufferSize: 0,
                FileOptions.Asynchronous | FileOptions.SequentialScan);
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    /// <summary>How many bytes of a file are there, or null when there is no such file.</summary>
    public long? Length(Guid id)
    {
        var file = new FileInfo(FinalPath(id));

        return file.Exists ? file.Length : null;
    }

    /// <summary>Where a finished file's bytes are, for the process that makes its thumbnail.</summary>
    internal string PathOf(Guid id) => FinalPath(id);

    /// <summary>
    ///     A file's thumbnail, empty when the file was found to have none, or null when neither is known. The id must be a
    ///     finished file's: until then its upload is at the same path.
    /// </summary>
    public byte[]? ReadThumbnail(Guid id)
    {
        try
        {
            return File.ReadAllBytes(TempPath(id));
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    /// <summary>
    ///     Keeps a finished file's thumbnail, or an empty one when it has none. Answers false, and keeps nothing, when the
    ///     file was deleted meanwhile.
    /// </summary>
    public async Task<bool> KeepThumbnail(Guid id, byte[] thumbnail)
    {
        var part = Guid.NewGuid();

        try
        {
            await using (var temp = CreateTemp(part))
            {
                await temp.WriteAsync(thumbnail);
                await temp.FlushAsync();

                // Or a power cut could leave an empty one, which says that there is none
                RandomAccess.FlushToDisk(temp.SafeFileHandle);
            }

            File.Move(TempPath(part), TempPath(id), overwrite: true);
        }
        catch
        {
            DeleteTemp(part);
            throw;
        }

        // In this order, against Delete's: whichever of the two comes second deletes the thumbnail
        if (File.Exists(FinalPath(id)))
            return true;

        DeleteTemp(id);

        return false;
    }

    /// <summary>
    ///     Deletes a file's bytes and its thumbnail; ones already gone count as deleted. A failure is logged and answered
    ///     with false, not thrown: the row is gone by now, so the sweep tries again.
    /// </summary>
    public bool Delete(Guid id)
    {
        var deleted = TryDelete(FinalPath(id));

        return TryDelete(TempPath(id)) && deleted;
    }

    /// <summary>Deletes what an upload that didn't finish had written, or a file's thumbnail.</summary>
    public bool DeleteTemp(Guid id) => TryDelete(TempPath(id));

    /// <summary>The finished files last written before <paramref name="cutoff" />.</summary>
    public IEnumerable<Guid> KeptBefore(DateTimeOffset cutoff) => WrittenBefore(_root, cutoff);

    /// <summary>
    ///     The unfinished uploads last written before <paramref name="cutoff" />, and the thumbnails made before it whose
    ///     file is gone.
    /// </summary>
    public IEnumerable<Guid> TempsBefore(DateTimeOffset cutoff) =>
        WrittenBefore(_temp, cutoff).Where(id => !File.Exists(FinalPath(id)));

    /// <summary>The files found before <paramref name="cutoff" /> to have no thumbnail.</summary>
    public IEnumerable<Guid> WithoutThumbnailBefore(DateTimeOffset cutoff) =>
        WrittenBefore(_temp, cutoff, onlyEmpty: true).Where(id => File.Exists(FinalPath(id)));

    /// <summary>Only names this class gives: anything else in the directory isn't its to delete.</summary>
    private static IEnumerable<Guid> WrittenBefore(string path, DateTimeOffset cutoff, bool onlyEmpty = false)
    {
        var directory = new DirectoryInfo(path);

        if (!directory.Exists)
            yield break;

        foreach (var file in directory.EnumerateFiles())
            if (Guid.TryParseExact(file.Name, "N", out var id) && file.LastWriteTimeUtc < cutoff.UtcDateTime &&
                (!onlyEmpty || file.Length == 0))
                yield return id;
    }

    private bool TryDelete(string path)
    {
        try
        {
            File.Delete(path);

            return true;
        }
        catch (DirectoryNotFoundException)
        {
            // Nothing was ever stored
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            LogNotDeleted(ex);

            return false;
        }
    }

    private string FinalPath(Guid id) => Path.Combine(_root, id.ToString("N"));

    private string TempPath(Guid id) => Path.Combine(_temp, id.ToString("N"));

    /// <summary>
    ///     Flushes a directory to disk on Linux, which .NET has no call for: without it a power cut can lose a rename
    ///     although the file's own bytes were flushed. Windows, which only ever runs development, needs none.
    /// </summary>
    internal static void SyncDirectory(string path)
    {
        if (!OperatingSystem.IsLinux())
            return;

        var descriptor = Open(path, OpenReadOnlyCloseOnExec);

        if (descriptor < 0)
            throw new IOException("Could not open a directory to flush it", Marshal.GetLastPInvokeError());

        try
        {
            if (Fsync(descriptor) != 0)
                throw new IOException("Could not flush a directory", Marshal.GetLastPInvokeError());
        }
        finally
        {
            _ = Close(descriptor);
        }
    }

    /// <summary><c>O_RDONLY | O_CLOEXEC</c>, the same on x64 and arm64.</summary>
    private const int OpenReadOnlyCloseOnExec = 0x80000;

    [DllImport("libc", EntryPoint = "open", SetLastError = true)]
    private static extern int Open([MarshalAs(UnmanagedType.LPUTF8Str)] string path, int flags);

    [DllImport("libc", EntryPoint = "fsync", SetLastError = true)]
    private static extern int Fsync(int descriptor);

    [DllImport("libc", EntryPoint = "close", SetLastError = true)]
    private static extern int Close(int descriptor);

    [LoggerMessage(LogLevel.Warning, "Could not delete a file's bytes; the sweep will try again")]
    private partial void LogNotDeleted(Exception exception);
}
