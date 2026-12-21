using System.Threading.Channels;

namespace Passel.Api.Events;

/// <summary>One server-sent event, with its <c>data</c> already serialised to one line of JSON.</summary>
public sealed record ServerEvent(string Name, string Data)
{
    public static readonly ServerEvent Resync = new("resync", "{}");
    public static readonly ServerEvent Ping = new("ping", "{}");
}

/// <summary>
///     The open event streams in this process, by user. <see cref="ItemNotificationListener" /> publishes to them;
///     each stream reads its own bounded queue.
/// </summary>
public sealed class EventHub(ILogger<EventHub> logger)
{
    /// <summary>How many events a stream may fall behind by before it is closed. The client reconnects and resyncs.</summary>
    private const int QueueCapacity = 256;

    private readonly ILogger<EventHub> _logger = logger;

    private readonly Lock _lock = new();
    private readonly Dictionary<Guid, List<Subscription>> _byUser = [];

    public bool HasSubscribers(Guid userId)
    {
        lock (_lock)
            return _byUser.ContainsKey(userId);
    }

    /// <summary>
    ///     Opens a queue for one stream of <paramref name="userId" />'s events, from the installation with
    ///     <paramref name="sessionId" />, or null for the development scheme without a device, which has none. Dispose it when the stream
    ///     ends.
    /// </summary>
    public Subscription Subscribe(Guid userId, Guid? sessionId = null)
    {
        var subscription = new Subscription(this,
            userId,
            sessionId,
            Channel.CreateBounded<ServerEvent>(new BoundedChannelOptions(QueueCapacity)
            {
                SingleReader = true,
                FullMode = BoundedChannelFullMode.Wait,
            }));

        lock (_lock)
        {
            if (!_byUser.TryGetValue(userId, out var list))
                _byUser[userId] = list = [];

            list.Add(subscription);
        }

        return subscription;
    }

    /// <summary>Queues an event on every open stream of <paramref name="userId" />.</summary>
    public void Publish(Guid userId, ServerEvent serverEvent)
    {
        foreach (var subscription in Snapshot(userId))
            subscription.Offer(serverEvent);
    }

    /// <summary>Queues an event on every open stream, of every user.</summary>
    public void PublishToAll(ServerEvent serverEvent)
    {
        foreach (var subscription in Snapshot(null))
            subscription.Offer(serverEvent);
    }

    /// <summary>
    ///     Ends every open stream of <paramref name="userId" />, whose account was deleted, at once: even one in the
    ///     middle of a slow write, and without sending what is still queued.
    /// </summary>
    public void Close(Guid userId)
    {
        foreach (var subscription in Snapshot(userId))
            subscription.Close();
    }

    /// <summary>
    ///     Ends the open streams of one installation of <paramref name="userId" />, which was signed out, by itself,
    ///     from another device or by a reused refresh token, at once, as <see cref="Close" /> does.
    /// </summary>
    public void Close(Guid userId, Guid sessionId)
    {
        foreach (var subscription in Snapshot(userId).Where(s => s.SessionId == sessionId))
            subscription.Close();
    }

    /// <summary>The installations with an open stream in this process, with their users; none of the development scheme's without a device.</summary>
    public (Guid UserId, Guid SessionId)[] SubscribedSessions()
    {
        lock (_lock)
            return
            [
                .._byUser.Values.SelectMany(l => l)
                    .Where(s => s.SessionId is not null)
                    .Select(s => (s.UserId, s.SessionId!.Value))
                    .Distinct(),
            ];
    }

    /// <summary>The users with an open stream in this process.</summary>
    public Guid[] SubscribedUsers()
    {
        lock (_lock)
            return [.._byUser.Keys];
    }

    /// <summary>Ends every open stream, so that shutting down doesn't wait for clients to leave.</summary>
    public void CompleteAll()
    {
        foreach (var subscription in Snapshot(null))
            subscription.Complete();
    }

    private Subscription[] Snapshot(Guid? userId)
    {
        lock (_lock)
            return userId is { } id
                ? _byUser.TryGetValue(id, out var list) ? [..list] : []
                : [.._byUser.Values.SelectMany(l => l)];
    }

    private void Remove(Subscription subscription)
    {
        lock (_lock)
        {
            if (_byUser.TryGetValue(subscription.UserId, out var list) && list.Remove(subscription) && list.Count is 0)
                _byUser.Remove(subscription.UserId);
        }
    }

    /// <summary>One stream's queue of events.</summary>
    public sealed class Subscription(EventHub hub, Guid userId, Guid? sessionId, Channel<ServerEvent> channel)
        : IDisposable
    {
        public Guid UserId { get; } = userId;

        /// <summary>The installation the stream was opened from, or null under the development scheme without a device.</summary>
        public Guid? SessionId { get; } = sessionId;

        private readonly CancellationTokenSource _closed = new();

        public ChannelReader<ServerEvent> Reader => channel.Reader;

        /// <summary>
        ///     Cancelled when the stream must end at once, even in the middle of a write, rather than drain its queue:
        ///     it fell behind, so its events are stale, or its account was deleted, or its installation was signed out.
        /// </summary>
        public CancellationToken Closed => _closed.Token;

        public void Dispose()
        {
            channel.Writer.TryComplete();
            hub.Remove(this);
            _closed.Dispose();
        }

        internal void Offer(ServerEvent serverEvent)
        {
            if (channel.Writer.TryWrite(serverEvent))
                return;

            // Full (the client is too slow) or already complete. Closing the stream makes the client reconnect and
            // start again from a resync, so nothing is lost.
            if (!channel.Writer.TryComplete())
                return;

            hub._logger.LogWarning("Closed an event stream of user {UserId} that fell behind", UserId);
            Cancel();
        }

        internal void Close()
        {
            channel.Writer.TryComplete();
            Cancel();
        }

        private void Cancel()
        {
            try
            {
                _closed.Cancel();
            }
            catch (ObjectDisposedException)
            {
                // The stream has already ended
            }
        }

        internal void Complete() => channel.Writer.TryComplete();
    }
}
