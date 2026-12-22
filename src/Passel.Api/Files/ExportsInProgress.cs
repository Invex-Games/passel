namespace Passel.Api.Files;

/// <summary>
///     The users whose files are being exported: one export each at a time, since one can send 1 GB. A limit per minute
///     wouldn't do, as an export can take far longer than that.
/// </summary>
/// <remarks>In memory, so each API instance counts on its own, as the rate limits do; production runs one.</remarks>
public sealed class ExportsInProgress
{
    /// <summary>
    ///     What a refused export is told to wait. Nobody knows when the other one ends, so it is only how often to ask.
    /// </summary>
    public static readonly TimeSpan RetryAfter = TimeSpan.FromSeconds(30);

    private readonly HashSet<Guid> _users = [];
    private readonly Lock _lock = new();

    /// <summary>Takes the user's one place until it is disposed, or returns null when an export of theirs has it.</summary>
    public IDisposable? TryStart(Guid userId)
    {
        lock (_lock)
            return _users.Add(userId) ? new Place(this, userId) : null;
    }

    /// <summary>How many exports are running, for the tests.</summary>
    internal int Count
    {
        get
        {
            lock (_lock)
                return _users.Count;
        }
    }

    private sealed class Place(ExportsInProgress exports, Guid userId) : IDisposable
    {
        private bool _left;

        public void Dispose()
        {
            lock (exports._lock)
            {
                // Once: by a second time another export may have it
                if (!_left)
                    exports._users.Remove(userId);

                _left = true;
            }
        }
    }
}
