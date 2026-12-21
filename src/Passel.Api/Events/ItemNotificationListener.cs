using System.Text.Json;
using System.Threading.Channels;
using Marten;
using Microsoft.Extensions.Options;
using Npgsql;
using Passel.Api.Ids;
using Passel.Api.Items;
using JsonOptions = Microsoft.AspNetCore.Http.Json.JsonOptions;

namespace Passel.Api.Events;

/// <summary>
///     Holds one PostgreSQL connection that <c>LISTEN</c>s on <see cref="ItemNotification.Channel" />, and turns each
///     notification into an event on the owner's open streams. Notifications are handled one at a time, in the order
///     PostgreSQL delivers them, which is commit order.
/// </summary>
/// <remarks>
///     Every API instance hears every change, so streams work with more than one instance. If the connection drops,
///     notifications sent meanwhile are lost, so after reconnecting every open stream gets a <c>resync</c>.
/// </remarks>
public sealed class ItemNotificationListener(
    NpgsqlDataSource dataSource,
    IDocumentStore store,
    EventHub hub,
    PublicIds ids,
    IOptions<JsonOptions> jsonOptions,
    ILogger<ItemNotificationListener> logger) : IHostedService, IAsyncDisposable
{
    private static readonly TimeSpan MaxBackoff = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan ProbeInterval = TimeSpan.FromSeconds(30);

    /// <summary>Queued after a reconnect: not a payload PostgreSQL can send, since a payload is never empty.</summary>
    private const string ResyncAll = "";

    /// <summary>How many notifications may wait for the dispatcher before the backlog is replaced by a resync.</summary>
    private const int MaxBacklog = 1024;

    private readonly Channel<string> _payloads = Channel.CreateBounded<string>(new BoundedChannelOptions(MaxBacklog)
    {
        SingleReader = true,
        SingleWriter = true,
        FullMode = BoundedChannelFullMode.Wait,
    });

    /// <summary>1 once a notification was dropped because the backlog was full.</summary>
    private int _overflowed;

    /// <summary>1 once <see cref="DisposeAsync" /> has begun.</summary>
    private int _disposed;

    private readonly CancellationTokenSource _stopping = new();
    private NpgsqlConnection? _connection;
    private Task? _listening;
    private Task? _dispatching;

    /// <summary>
    ///     Starts listening before the API serves requests, so a stream opened at once misses nothing. If the database
    ///     isn't reachable yet, it keeps trying in the background instead of failing the start.
    /// </summary>
    public async Task StartAsync(CancellationToken cancellationToken)
    {
        try
        {
            _connection = await Connect(cancellationToken);
        }
        catch (Exception ex) when (ex is NpgsqlException or TimeoutException)
        {
            logger.LogWarning(ex, "Could not listen for item changes yet; retrying in the background");
        }

        _listening = Listen(_stopping.Token);
        _dispatching = Dispatch(_stopping.Token);
    }

    /// <remarks>
    ///     Does nothing once the listener is disposed: the host can stop its services after the service provider has
    ///     already disposed them, as <c>WebApplicationFactory</c> may when a test ends.
    /// </remarks>
    public async Task StopAsync(CancellationToken cancellationToken)
    {
        if (Volatile.Read(ref _disposed) == 1)
            return;

        try
        {
            await _stopping.CancelAsync();
        }
        catch (ObjectDisposedException)
        {
            // Disposed between the check and the cancel: DisposeAsync stops the loops itself
            return;
        }

        foreach (var task in new[] { _listening, _dispatching }.OfType<Task>())
            await task.WaitAsync(cancellationToken).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
    }

    public async ValueTask DisposeAsync()
    {
        if (Interlocked.Exchange(ref _disposed, 1) == 1)
            return;

        // StopAsync may have given up waiting when shutdown timed out: let the loops finish before their
        // cancellation source and connection go
        await _stopping.CancelAsync();

        foreach (var task in new[] { _listening, _dispatching }.OfType<Task>())
            await task.ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);

        _stopping.Dispose();

        if (_connection is not null)
            await _connection.DisposeAsync();
    }

    private async Task<NpgsqlConnection> Connect(CancellationToken cancellationToken)
    {
        var connection = await dataSource.OpenConnectionAsync(cancellationToken);

        try
        {
            connection.Notification += (_, e) => Enqueue(e.Payload);

            await using var listen = new NpgsqlCommand($"LISTEN {ItemNotification.Channel}", connection);
            await listen.ExecuteNonQueryAsync(cancellationToken);

            return connection;
        }
        catch
        {
            await connection.DisposeAsync();

            throw;
        }
    }

    private async Task Listen(CancellationToken cancellationToken)
    {
        var backoff = TimeSpan.FromSeconds(1);

        while (!cancellationToken.IsCancellationRequested)
        {
            try
            {
                if (_connection is null)
                {
                    _connection = await Connect(cancellationToken);
                    logger.LogInformation("Listening for item changes again; resyncing every open stream");
                    // Through the dispatcher, so a change it is still handling from before the outage can't be
                    // announced after the resync
                    Enqueue(ResyncAll);
                }

                backoff = TimeSpan.FromSeconds(1);

                // Notifications arrive through the Notification event while this waits. A quiet connection is
                // probed now and then, so one that died without a word is noticed and replaced.
                while (true)
                    if (!await _connection.WaitAsync(ProbeInterval, cancellationToken))
                    {
                        await using var probe = new NpgsqlCommand("select 1", _connection);
                        await probe.ExecuteScalarAsync(cancellationToken);
                    }
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Lost the connection that listens for item changes; reconnecting in {Delay}",
                    backoff);

                if (_connection is not null)
                {
                    await _connection.DisposeAsync();
                    _connection = null;
                }

                try
                {
                    await Task.Delay(backoff, cancellationToken);
                }
                catch (OperationCanceledException)
                {
                    return;
                }

                backoff = TimeSpan.FromTicks(Math.Min(backoff.Ticks * 2, MaxBackoff.Ticks));
            }
        }
    }

    private async Task Dispatch(CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var payload in _payloads.Reader.ReadAllAsync(cancellationToken))
            {
                if (Interlocked.Exchange(ref _overflowed, 0) == 1)
                {
                    // Changes were dropped, so the backlog is incomplete: skip what is left of it and start every
                    // stream again. Anything queued after this point is announced after the resync, in order.
                    while (_payloads.Reader.TryRead(out _))
                    {
                        // Discard: the resync below replaces every change still queued
                    }

                    logger.LogWarning("The item change backlog overflowed: sent resync to every stream");
                    await ResyncEveryStream(cancellationToken);

                    continue;
                }

                try
                {
                    await Handle(payload, cancellationToken);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    // An event that can't be delivered is replaced by a resync for that user, if we know who
                    logger.LogError(ex, "Could not deliver an item change");

                    if (ItemNotification.Parse(payload) is { } notification)
                        hub.Publish(notification.UserId, ServerEvent.Resync);
                }
            }
        }
        catch (OperationCanceledException)
        {
            // Stopping
        }
    }

    /// <summary>
    ///     Sends every open stream a resync, after notifications were lost. One of them may have been an account's
    ///     deletion, or a device signed out from another, which a resync doesn't make up for, so the streams of accounts
    ///     and installations that no longer exist are closed instead.
    /// </summary>
    private async Task ResyncEveryStream(CancellationToken cancellationToken)
    {
        try
        {
            var subscribed = hub.SubscribedUsers();

            if (subscribed.Length > 0)
            {
                await using var command = dataSource.CreateCommand(
                    $"select id from {Database.PasselStore.SchemaName}.{Auth.Installations.UserTableName} where id = any($1)");

                command.Parameters.Add(new() { Value = subscribed });

                var existing = new HashSet<Guid>();

                await using (var reader = await command.ExecuteReaderAsync(cancellationToken))
                    while (await reader.ReadAsync(cancellationToken))
                        existing.Add(reader.GetGuid(0));

                foreach (var userId in subscribed.Where(u => !existing.Contains(u)))
                    hub.Close(userId);
            }

            var sessions = hub.SubscribedSessions();

            if (sessions.Length > 0)
            {
                await using var command = dataSource.CreateCommand(
                    $"select session_id from {Auth.Installations.Table} where session_id = any($1)");

                command.Parameters.Add(new() { Value = sessions.Select(s => s.SessionId).ToArray() });

                var existing = new HashSet<Guid>();

                await using (var reader = await command.ExecuteReaderAsync(cancellationToken))
                    while (await reader.ReadAsync(cancellationToken))
                        existing.Add(reader.GetGuid(0));

                foreach (var (userId, sessionId) in sessions.Where(s => !existing.Contains(s.SessionId)))
                    hub.Close(userId, sessionId);
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            // The resync still goes out: a deleted account's or signed-out device's stream then lasts until its access
            // token expires
            logger.LogWarning(ex, "Could not check which streams' accounts still exist");
        }

        hub.PublishToAll(ServerEvent.Resync);
    }

    /// <summary>
    ///     Queues a payload for the dispatcher. When the backlog is full the payload is dropped and the dispatcher told,
    ///     so it sends a resync instead: a slow database never makes the backlog grow without limit.
    /// </summary>
    private void Enqueue(string payload)
    {
        if (_payloads.Writer.TryWrite(payload))
            return;

        Volatile.Write(ref _overflowed, 1);

        // The dispatcher may have emptied the backlog since the write failed, and then nothing would wake it to see
        // the flag. Queue a resync too: if that fails, the backlog is still full, so the dispatcher will wake anyway.
        _payloads.Writer.TryWrite(ResyncAll);
    }

    private async Task Handle(string payload, CancellationToken cancellationToken)
    {
        if (payload == ResyncAll)
        {
            await ResyncEveryStream(cancellationToken);

            return;
        }

        if (ItemNotification.Parse(payload) is not { } notification)
        {
            logger.LogWarning("Ignored a malformed item notification");

            return;
        }

        if (!hub.HasSubscribers(notification.UserId))
            return;

        switch (notification.Type)
        {
            case ItemNotification.Created:
                await using (var session = store.QuerySession())
                {
                    // Already deleted again: its item-deleted event follows, and there is nothing to announce
                    if (await session.LoadAsync<ItemDocument>(notification.ItemId, cancellationToken) is not
                        { } item || item.ToResponse(ids) is not { } response)
                        return;

                    hub.Publish(notification.UserId,
                        new("item-created",
                            JsonSerializer.Serialize<ItemResponse>(response, jsonOptions.Value.SerializerOptions)));
                }

                break;

            // Every item went with the account, and the streams end rather than announce each one
            case ItemNotification.AccountDeleted:
                hub.Close(notification.UserId);

                break;

            // A device signed out from another one: only its own streams end
            case ItemNotification.SignedOut when notification.SessionId is { } sessionId:
                hub.Close(notification.UserId, sessionId);

                break;

            case ItemNotification.Deleted:
                hub.Publish(notification.UserId,
                    new("item-deleted",
                        JsonSerializer.Serialize(new ItemDeletedEvent(ids.Encode(notification.ItemId)),
                            jsonOptions.Value.SerializerOptions)));

                break;
        }
    }
}
