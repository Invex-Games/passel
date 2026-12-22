using System.Threading.RateLimiting;
using Microsoft.Extensions.Options;

namespace Passel.Api.Limits;

/// <summary>The per-user and per-address limits, in the <c>RateLimits</c> section.</summary>
public sealed class RateLimitOptions
{
    public const string SectionName = "RateLimits";

    /// <summary>Sends one user may make in any 60 seconds (decision 0017).</summary>
    public int SendsPerMinute { get; set; } = 60;

    /// <summary>Uploads one user may start in any 60 seconds: the same as sends, since a file takes one of each.</summary>
    public int UploadsPerMinute { get; set; } = 60;

    /// <summary>Google sign-ins one client address may try a minute.</summary>
    public int SignInsPerAddressPerMinute { get; set; } = 10;

    /// <summary>Refreshes one client address may try a minute.</summary>
    public int RefreshesPerAddressPerMinute { get; set; } = 30;
}

/// <summary>
///     Something a user may do at most so often in any 60 seconds, such as sending. A sliding log of each user's
///     accepted sends rather than a fixed window, which would let twice the limit through across a window's edge. A
///     refused send isn't logged, so a client that keeps trying gets in as soon as its oldest send is a minute old.
/// </summary>
/// <remarks>
///     In memory, so each API instance counts on its own. Production runs one: the compose file has a single
///     <c>api</c> service, and a deploy stops the old container before it starts the new one. A user's log holds at
///     most the limit's timestamps, and logs idle for a minute are dropped.
/// </remarks>
public abstract class UserLimiter(int limit, TimeProvider time)
{
    public static readonly TimeSpan Window = TimeSpan.FromMinutes(1);

    private readonly int _limit = limit;

    /// <summary>How many a user may make in any 60 seconds.</summary>
    public int Limit => _limit;
    private readonly Dictionary<Guid, Queue<DateTimeOffset>> _logs = [];
    private readonly Lock _lock = new();
    private DateTimeOffset _lastSweep = time.GetUtcNow();

    /// <summary>Takes one send's place in the user's minute, or says how long until there is one.</summary>
    public bool TryAcquire(Guid userId, out TimeSpan retryAfter)
    {
        lock (_lock)
        {
            // Read under the lock, so each log is in time order: the sweep and the window take its head as the oldest
            // send and its tail as the newest
            var now = time.GetUtcNow();
            var since = now - Window;

            if (now - _lastSweep >= Window)
                Sweep(now, since);

            if (!_logs.TryGetValue(userId, out var log))
                _logs[userId] = log = new(Math.Min(_limit, 16));

            while (log.TryPeek(out var oldest) && oldest <= since)
                log.Dequeue();

            if (log.Count < _limit)
            {
                log.Enqueue(now);
                retryAfter = TimeSpan.Zero;

                return true;
            }

            // Full: room comes when the oldest send leaves the window
            retryAfter = log.Count > 0 ? log.Peek() + Window - now : Window;

            return false;
        }
    }

    /// <summary>Drops every log whose newest send is over a minute old, so users who stopped sending cost nothing.</summary>
    private void Sweep(DateTimeOffset now, DateTimeOffset since)
    {
        _lastSweep = now;

        foreach (var (userId, log) in _logs)
            if (log.Count == 0 || log.Last() <= since)
                _logs.Remove(userId);
    }

    /// <summary>The users with a log, for the tests.</summary>
    internal int Tracked
    {
        get
        {
            lock (_lock)
                return _logs.Count;
        }
    }
}

/// <summary>Sends per user (decision 0017), of every kind.</summary>
public sealed class SendLimiter(IOptions<RateLimitOptions> options, TimeProvider time)
    : UserLimiter(options.Value.SendsPerMinute, time);

/// <summary>Uploads per user, apart from sends, so sending notes doesn't use up a file's.</summary>
public sealed class UploadLimiter(IOptions<RateLimitOptions> options, TimeProvider time)
    : UserLimiter(options.Value.UploadsPerMinute, time);

/// <summary>
///     The anonymous auth endpoints' limits, per client address: Google sign-in and refresh each have their own
///     allowance, so a flood of one can't use up the other. Fixed windows of a minute.
/// </summary>
/// <remarks>
///     In memory, for the same reason as <see cref="UserLimiter" />, and because a client address is kept nowhere else:
///     the keys are forgotten once idle, and never logged or stored.
/// </remarks>
public sealed class AuthLimiter : IAsyncDisposable
{
    public const string SignIn = "google";
    public const string Refresh = "refresh";

    private static readonly TimeSpan Window = TimeSpan.FromMinutes(1);

    private readonly ClientAddress _address;
    private readonly PartitionedRateLimiter<(string Endpoint, string Address)> _limiter;

    public AuthLimiter(IOptions<RateLimitOptions> options, ClientAddress address)
    {
        var settings = options.Value;
        _address = address;

        _limiter = PartitionedRateLimiter.Create<(string Endpoint, string Address), (string, string)>(key =>
            RateLimitPartition.GetFixedWindowLimiter(key, k => new FixedWindowRateLimiterOptions
            {
                PermitLimit = k.Item1 == SignIn ? settings.SignInsPerAddressPerMinute : settings.RefreshesPerAddressPerMinute,
                Window = Window,
                QueueLimit = 0,
                AutoReplenishment = true,
            }));
    }

    /// <summary>Takes one request's permit for the endpoint, or says how long until there is one.</summary>
    public bool TryAcquire(string endpoint, HttpContext context, out TimeSpan retryAfter)
    {
        using var lease = _limiter.AttemptAcquire((endpoint, _address.Key(context)));

        retryAfter = lease.TryGetMetadata(MetadataName.RetryAfter, out var after) ? after : Window;

        return lease.IsAcquired;
    }

    public ValueTask DisposeAsync() => _limiter.DisposeAsync();
}
