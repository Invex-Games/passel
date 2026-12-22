namespace Passel.Api.Files;

/// <summary>
///     The bytes each user has on the way, so that uploads running at once share the user's quota rather than each
///     having all that is left of it.
/// </summary>
/// <remarks>
///     In memory, so each API instance counts on its own, as the rate limits do; production runs one. It only refuses an
///     upload early: <see cref="StoredFiles.Add" /> decides, in the database, whether a finished one still fits.
/// </remarks>
public sealed class UploadsInProgress
{
    private readonly Dictionary<Guid, long> _bytes = [];
    private readonly Lock _lock = new();

    /// <summary>
    ///     Starts counting an upload. Its bytes and the user's other uploads' may together take up
    ///     <paramref name="room" />.
    /// </summary>
    public Upload Start(Guid userId, long room) => new(this, userId, room);

    /// <summary>The users with an upload on the way, for the tests.</summary>
    internal int Tracked
    {
        get
        {
            lock (_lock)
                return _bytes.Count;
        }
    }

    /// <summary>One upload's part of its user's room, given back when disposed.</summary>
    public sealed class Upload : IDisposable
    {
        private readonly UploadsInProgress _uploads;
        private readonly Guid _userId;
        private readonly long _room;
        private long _reserved;

        internal Upload(UploadsInProgress uploads, Guid userId, long room)
        {
            _uploads = uploads;
            _userId = userId;
            _room = room;
        }

        /// <summary>Makes the upload's part at least <paramref name="total" /> bytes, or answers false when they don't fit.</summary>
        public bool TryReserve(long total)
        {
            if (total <= _reserved)
                return true;

            lock (_uploads._lock)
            {
                var all = _uploads._bytes.GetValueOrDefault(_userId) - _reserved + total;

                if (all > _room)
                    return false;

                _uploads._bytes[_userId] = all;
                _reserved = total;

                return true;
            }
        }

        public void Dispose()
        {
            lock (_uploads._lock)
            {
                if (_reserved == 0)
                    return;

                var left = _uploads._bytes[_userId] - _reserved;
                _reserved = 0;

                if (left > 0)
                    _uploads._bytes[_userId] = left;
                else
                    _uploads._bytes.Remove(_userId);
            }
        }
    }
}
