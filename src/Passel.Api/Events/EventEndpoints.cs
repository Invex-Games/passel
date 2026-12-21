using System.Text;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.Extensions.Options;
using Passel.Api.Auth;
using Passel.Api.Users;

namespace Passel.Api.Events;

/// <summary>The <c>Events</c> configuration section.</summary>
public sealed class EventOptions
{
    public const string SectionName = "Events";

    /// <summary>How long a stream may be quiet before the server sends <c>ping</c>. The contract says 20 seconds.</summary>
    public TimeSpan PingInterval { get; set; } = TimeSpan.FromSeconds(20);

    /// <summary>The <c>retry:</c> the first frame carries, in milliseconds.</summary>
    public int RetryMilliseconds { get; set; } = 3000;
}

/// <summary><c>GET /api/events</c>: the server-sent events stream of the caller's changes.</summary>
public static class EventEndpoints
{
    public static void MapEventEndpoints(this IEndpointRouteBuilder app) =>
        app.MapGet("/api/events", StreamEvents).WithName("streamEvents").WithTags("Events");

    private static async Task StreamEvents(
        HttpContext context,
        EventHub hub,
        IOptions<EventOptions> options,
        IHostApplicationLifetime lifetime,
        TimeProvider time,
        UserAccounts users,
        Installations installations)
    {
        // Subscribe before the resync is written, so every change after it is either in the client's fetch of the
        // first page or arrives as an event. The server keeps no log of events, so it ignores Last-Event-ID and
        // always starts with resync.
        using var subscription = hub.Subscribe(context.User.UserId(), context.User.SessionId());

        // An account deleted after this request was authenticated, but before the stream subscribed, would never hear
        // that it was: its deletion ends only the streams already open. Looking again now, after subscribing, closes
        // that gap, since a deletion committed from here on reaches this subscription
        // The same for a device signed out, by itself, from another device or by a reused refresh token: that ends only
        // the streams already open
        if (await users.Find(subscription.UserId, context.RequestAborted) is null ||
            (subscription.SessionId is { } sessionId &&
             !await installations.IsActive(sessionId, subscription.UserId, context.RequestAborted)))
        {
            context.Response.StatusCode = StatusCodes.Status401Unauthorized;

            return;
        }

        // A stream ends when the access token that opened it expires, and the client reconnects with a fresh one.
        // The development scheme's streams have no token, so they don't, with a device or without
        using var expired = new CancellationTokenSource();

        await using var expiry = context.User.AccessTokenExpiresAt() is { } expiresAt
            ? CancelAfterExpiry(expired, expiresAt, time)
            : null;

        using var ended = CancellationTokenSource.CreateLinkedTokenSource(context.RequestAborted,
            lifetime.ApplicationStopping,
            subscription.Closed,
            expired.Token);

        var response = context.Response;
        response.StatusCode = StatusCodes.Status200OK;
        response.ContentType = "text/event-stream";
        response.Headers.CacheControl = "no-store";
        context.Features.Get<IHttpResponseBodyFeature>()?.DisableBuffering();

        var writer = new EventWriter(response);

        try
        {
            await writer.Write(ServerEvent.Resync, options.Value.RetryMilliseconds, ended.Token);

            while (true)
            {
                using var quiet = CancellationTokenSource.CreateLinkedTokenSource(ended.Token);
                quiet.CancelAfter(options.Value.PingInterval);

                bool more;

                try
                {
                    more = await subscription.Reader.WaitToReadAsync(quiet.Token);
                }
                catch (OperationCanceledException) when (!ended.IsCancellationRequested)
                {
                    await writer.Write(ServerEvent.Ping, null, ended.Token);

                    continue;
                }

                // Completed: the stream ended. The client reconnects.
                if (!more)
                    return;

                while (subscription.Reader.TryRead(out var serverEvent))
                    await writer.Write(serverEvent, null, ended.Token);
            }
        }
        catch (OperationCanceledException) when (ended.IsCancellationRequested)
        {
            // The client left, the server is stopping, the stream fell behind, its account was deleted, its device
            // was signed out, or its access token expired
        }
    }

    /// <summary>
    ///     Cancels <paramref name="expired" /> once the clock is past <paramref name="expiresAt" />, and never before: a
    ///     stream that ended sooner would leave its client a token that still opens a new stream. A timer can fire a millisecond or more early, since it rounds its delay down to
    ///     whole milliseconds and runs on a coarser clock than the one tokens are checked against, so each time it fires
    ///     it looks at the clock and, if it was early, waits again for what is left.
    /// </summary>
    internal static ITimer CancelAfterExpiry(CancellationTokenSource expired, DateTimeOffset expiresAt, TimeProvider time)
    {
        ITimer? timer = null;

        // Armed only once the callback can see it: a token already expired would otherwise fire before the assignment
        timer = time.CreateTimer(_ =>
        {
            var left = expiresAt - time.GetUtcNow();

            if (left < TimeSpan.Zero)
                expired.Cancel();
            else
                timer!.Change(left + TimeSpan.FromMilliseconds(1), Timeout.InfiniteTimeSpan);
        }, null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);

        timer.Change(TimeSpan.FromTicks(Math.Max(0, (expiresAt - time.GetUtcNow()).Ticks)), Timeout.InfiniteTimeSpan);

        return timer;
    }

    /// <summary>Writes frames and flushes each one, so every event leaves as soon as it happens.</summary>
    private sealed class EventWriter(HttpResponse response)
    {
        public async Task Write(ServerEvent serverEvent, int? retryMilliseconds, CancellationToken cancellationToken)
        {
            var frame = new StringBuilder();

            if (retryMilliseconds is { } retry)
                frame.Append("retry: ").Append(retry).Append('\n');

            // Data is one line of JSON: the serialiser escapes line breaks inside strings
            frame.Append("event: ").Append(serverEvent.Name).Append('\n')
                .Append("data: ").Append(serverEvent.Data).Append("\n\n");

            await response.WriteAsync(frame.ToString(), Encoding.UTF8, cancellationToken);
            await response.Body.FlushAsync(cancellationToken);
        }
    }
}
