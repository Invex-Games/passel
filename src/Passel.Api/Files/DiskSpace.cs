using Microsoft.Extensions.Options;

namespace Passel.Api.Files;

/// <summary>
///     Keeps uploads and thumbnails from using up the disk, which the database shares: together they must leave
///     <see cref="FileStoreOptions.MinFreeBytes" /> free (decision 0019).
/// </summary>
/// <remarks>
///     The disk's free space doesn't show the bytes that are still to be written, so those are counted here, for every
///     user's uploads and thumbnails at once. In memory, so each API instance counts on its own, as <see cref="UploadsInProgress" />
///     does.
/// </remarks>
public sealed partial class DiskSpace
{
    private readonly Func<long> _free;
    private readonly long _margin;
    private readonly ILogger<DiskSpace> _logger;
    private readonly Lock _lock = new();
    private long _coming;

    public DiskSpace(FileStorage storage, IOptions<FileStoreOptions> options, ILogger<DiskSpace> logger)
        : this(storage.FreeBytes, options.Value.MinFreeBytes, logger)
    {
    }

    /// <summary>With a disk of the tests' making.</summary>
    internal DiskSpace(Func<long> free, long margin, ILogger<DiskSpace> logger)
    {
        _free = free;
        _margin = margin;
        _logger = logger;
    }

    /// <summary>Starts counting an upload, or a thumbnail that is to be kept.</summary>
    public Upload Start() => new(this);

    /// <summary>What one upload has still to write, given back when disposed.</summary>
    public sealed class Upload : IDisposable
    {
        private readonly DiskSpace _disk;
        private long _coming;

        internal Upload(DiskSpace disk) => _disk = disk;

        /// <summary>
        ///     Counts this many more bytes as on their way, or answers false, and logs why, when the disk would then be
        ///     left without its margin. With 0 it only looks whether the margin still holds: other things fill the disk
        ///     too.
        /// </summary>
        /// <param name="quietly">Leaves the log out, for what nobody is refused.</param>
        public bool TryTake(long bytes, bool quietly = false)
        {
            long free;

            lock (_disk._lock)
            {
                free = _disk._free();

                if (free - _disk._coming - bytes >= _disk._margin)
                {
                    _disk._coming += bytes;
                    _coming += bytes;

                    return true;
                }
            }

            if (!quietly)
                _disk.LogLow(free, _disk._margin);

            return false;
        }

        /// <summary>These bytes are written, so the disk's own free space shows them.</summary>
        public void Written(long bytes)
        {
            lock (_disk._lock)
            {
                _disk._coming -= bytes;
                _coming -= bytes;
            }
        }

        public void Dispose() => Written(_coming);
    }

    [LoggerMessage(LogLevel.Warning,
        "Refused an upload: the disk has {FreeBytes} bytes free, and an upload must leave {MinFreeBytes} (Files:MinFreeBytes)")]
    private partial void LogLow(long freeBytes, long minFreeBytes);
}
