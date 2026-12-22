using Microsoft.Extensions.Options;

namespace Passel.Api.Files;

/// <summary>
///     The thumbnails of image files (decision 0019). Each is made when it is first asked for, whenever the file was
///     sent, and kept beside the files (<see cref="FileStorage" />), as is the finding that a file can't have one.
/// </summary>
/// <remarks>
///     A user has one made at a time, and all users a few (<see cref="ThumbnailOptions.AtOnce" />), so that someone with
///     many slow images holds up nobody but themselves. In memory, so each API instance counts on its own, as the rate
///     limits do; production runs one.
/// </remarks>
public sealed partial class Thumbnails(
    FileStorage storage,
    ThumbnailProcess process,
    IOptions<ThumbnailOptions> options,
    DiskSpace diskSpace,
    IHostApplicationLifetime lifetime,
    ILogger<Thumbnails> logger)
{
    public const string MediaType = "image/webp";

    /// <summary>What a request past <see cref="ThumbnailOptions.MaxWaiting" /> is told to wait.</summary>
    public static readonly TimeSpan RetryAfter = TimeSpan.FromSeconds(10);

    /// <summary>What even the smallest file takes on the disk.</summary>
    private const int DiskBlockBytes = 4096;

    private readonly Lock _lock = new();
    private readonly Dictionary<Guid, Task<byte[]?>> _making = [];
    private readonly Dictionary<Guid, Turns> _users = [];
    private readonly SemaphoreSlim _places = new(options.Value.AtOnce);
    private readonly CancellationToken _stopping = lifetime.ApplicationStopping;

    /// <summary>Whether a file of this type (<see cref="MediaTypes" />) may have a thumbnail.</summary>
    public static bool MayHave(string? mediaType) => mediaType is "image/jpeg" or "image/png" or "image/webp" or "image/gif";

    /// <summary>
    ///     The thumbnail of a file of the user's, made now if it wasn't before. No image means that the file has none, or
    ///     that it is gone. Busy means that too many of the user's are waiting already, or that the API is stopping.
    /// </summary>
    /// <param name="cancellationToken">Ends the wait only: one asked for is made, for the next request.</param>
    public async Task<(byte[]? Image, bool Busy)> Get(Guid userId, Guid fileId, CancellationToken cancellationToken)
    {
        if (storage.ReadThumbnail(fileId) is { } kept)
            return (Image(kept), false);

        Task<byte[]?>? making;

        lock (_lock)
        {
            // Several devices ask for a new item's at the same moment
            if (!_making.TryGetValue(fileId, out making))
            {
                if (!_users.TryGetValue(userId, out var turns))
                    _users[userId] = turns = new();

                if (turns.Count >= options.Value.MaxWaiting)
                    return (null, true);

                turns.Count++;
                _making[fileId] = making = Task.Run(() => MakeInTurn(userId, turns, fileId), CancellationToken.None);
            }
        }

        try
        {
            return (await making.WaitAsync(cancellationToken), false);
        }
        // A deploy, not a fault: a 500 for every request that waits would alert the owner
        catch (OperationCanceledException) when (_stopping.IsCancellationRequested)
        {
            return (null, true);
        }
    }

    private async Task<byte[]?> MakeInTurn(Guid userId, Turns turns, Guid fileId)
    {
        try
        {
            await turns.Next.WaitAsync(_stopping);

            try
            {
                await _places.WaitAsync(_stopping);

                try
                {
                    return await Make(fileId);
                }
                finally
                {
                    _places.Release();
                }
            }
            finally
            {
                turns.Next.Release();
            }
        }
        finally
        {
            lock (_lock)
            {
                _making.Remove(fileId);

                if (--turns.Count == 0)
                    _users.Remove(userId);
            }
        }
    }

    private async Task<byte[]?> Make(Guid fileId)
    {
        // It may have been made between the request's own look and its place in the queue
        if (storage.ReadThumbnail(fileId) is { } kept)
            return Image(kept);

        if (storage.Length(fileId) is not { } originalBytes)
            return null;

        var image = await process.Make(fileId, storage.PathOf(fileId), _stopping);

        // A user's thumbnails don't count towards their quota, so they never take more of the disk than their files do.
        // One that isn't kept is made again next time
        if (image is not null && image.Length > Math.Max(originalBytes, DiskBlockBytes))
            return image;

        try
        {
            // The disk's margin is for the database. What the uploads have still to write counts too
            using var disk = diskSpace.Start();

            if (image is not null && !disk.TryTake(image.Length, quietly: true))
                return image;

            return await storage.KeepThumbnail(fileId, image ?? []) ? image : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            LogNotKept(ex);

            return image;
        }
    }

    /// <summary>An empty one stands for a file that can't have any.</summary>
    private static byte[]? Image(byte[] kept) => kept.Length > 0 ? kept : null;

    /// <summary>One user's thumbnails on their way: how many, and whose turn it is.</summary>
    private sealed class Turns
    {
        public int Count { get; set; }

        public SemaphoreSlim Next { get; } = new(1);
    }

    /// <summary>How many are on their way, for the tests.</summary>
    internal int Waiting
    {
        get
        {
            lock (_lock)
                return _making.Count;
        }
    }

    [LoggerMessage(LogLevel.Warning, "Could not keep a thumbnail; it is made again next time")]
    private partial void LogNotKept(Exception exception);
}
