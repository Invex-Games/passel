using System.Threading.Channels;
using Passel.Api.Devices;

namespace Passel.Api.Push;

/// <summary>A new item to tell the sender's other devices about: whose it is, where it came from, and its public id and kind.</summary>
public sealed record PushJob(Guid UserId, Guid? FromSessionId, string ItemId, string Kind);

/// <summary>
///     The pushes waiting to go, so a send never waits for FCM (decision 0018): the send queues one job after its
///     item is committed, and <see cref="PushDispatcher" /> sends it in the background. With push off, nothing is
///     queued.
/// </summary>
/// <remarks>
///     Pushes are best effort. A job still queued when the API stops is lost, and so is one queued while the queue is
///     full; the item is still in the feed, and the app shows it when it next opens.
/// </remarks>
public sealed partial class PushQueue(bool enabled, ILogger<PushQueue> logger, string? problem = null)
{
    /// <summary>Why push is off although a key is set: it couldn't be read. Never quotes the key.</summary>
    public string? Problem => problem;

    /// <summary>How many jobs may wait. Far more than 100 users send in the time FCM takes to answer.</summary>
    private const int Capacity = 1024;

    private readonly Channel<PushJob> _jobs = Channel.CreateBounded<PushJob>(new BoundedChannelOptions(Capacity)
    {
        SingleReader = true,
        // Not DropWrite, whose TryWrite drops the job and still answers true. Enqueue never waits: when the queue
        // is full TryWrite answers false, and the job is dropped with a warning
        FullMode = BoundedChannelFullMode.Wait,
    });

    /// <summary>Whether push is on: the API has an FCM key.</summary>
    public bool Enabled => enabled;

    public ChannelReader<PushJob> Reader => _jobs.Reader;

    /// <summary>Queues a push, without waiting. Does nothing when push is off.</summary>
    public void Enqueue(PushJob job)
    {
        if (!enabled)
            return;

        if (!_jobs.Writer.TryWrite(job))
            LogFull();
    }

    /// <summary>Stops taking jobs, so the dispatcher can finish.</summary>
    public void Complete() => _jobs.Writer.TryComplete();

    [LoggerMessage(LogLevel.Warning, "Dropped a push: the push queue is full")]
    private partial void LogFull();
}

/// <summary>
///     Sends the queued pushes: for each new item, one FCM data message to each of the user's other devices that has
///     a token, retrying the ones FCM couldn't take yet, and deleting the tokens FCM says are gone.
/// </summary>
/// <remarks>
///     The message carries no item content (decision 0018): only what <see cref="Data" /> holds, so the app can fetch
///     the item over its own signed-in connection and show it in a notification. Google never sees what was sent.
/// </remarks>
public sealed partial class PushDispatcher(
    PushQueue queue,
    PushTokens tokens,
    IServiceProvider services,
    Ids.PublicIds ids,
    IHostEnvironment environment,
    TimeProvider time,
    ILogger<PushDispatcher> logger) : BackgroundService
{
    /// <summary>The <c>type</c> of the only message there is so far.</summary>
    public const string ItemCreated = "item-created";

    /// <summary>How many pushes are sent at once.</summary>
    private const int Concurrency = 4;

    /// <summary>How many times one push is tried before it is given up.</summary>
    internal const int MaxAttempts = 4;

    /// <summary>The longest wait between tries. A push whose <c>Retry-After</c> asks for longer is given up.</summary>
    private static readonly TimeSpan MaxDelay = TimeSpan.FromSeconds(60);

    /// <summary>
    ///     A message's <c>data</c>: all strings, as FCM requires. <c>deviceId</c> names the device it is for, so an app
    ///     that has since signed in again, perhaps to another account, drops a message meant for its earlier sign-in.
    /// </summary>
    public static Dictionary<string, string> Data(PushJob job, string deviceId) => new()
    {
        ["type"] = ItemCreated,
        ["itemId"] = job.ItemId,
        ["kind"] = job.Kind,
        ["deviceId"] = deviceId,
    };

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!queue.Enabled)
        {
            // Once, at startup: a server without the key is a choice, but in production it is worth seeing. A key that
            // is set but can't be read is a mistake, which alerts
            if (queue.Problem is { } problem)
                LogBadKey(problem);
            else if (environment.IsDevelopment())
                LogOffInDevelopment();
            else
                LogOff();

            return;
        }

        var fcm = services.GetRequiredService<FcmClient>();
        LogOn(fcm.ProjectId);

        try
        {
            await Parallel.ForEachAsync(queue.Reader.ReadAllAsync(stoppingToken),
                new ParallelOptions { MaxDegreeOfParallelism = Concurrency, CancellationToken = stoppingToken },
                async (job, cancellationToken) => await Push(fcm, job, cancellationToken));
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
        {
            // Stopping: whatever is still queued is dropped
        }
    }

    private async Task Push(FcmClient fcm, PushJob job, CancellationToken cancellationToken)
    {
        List<PushTarget> targets;

        try
        {
            targets = await tokens.Targets(job.UserId, job.FromSessionId, cancellationToken);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            LogNoTargets(ex);

            return;
        }

        await Task.WhenAll(targets.Select(target =>
            PushOne(fcm, target, Data(job, ids.Encode(target.SessionId)), cancellationToken)));
    }

    private async Task PushOne(FcmClient fcm, PushTarget target, Dictionary<string, string> data,
        CancellationToken cancellationToken)
    {
        try
        {
            for (var attempt = 1; ; attempt++)
            {
                var result = await fcm.Send(target.Token, data, cancellationToken);

                switch (result.Outcome)
                {
                    case PushOutcome.Sent or PushOutcome.Failed:
                        return;

                    case PushOutcome.Unregistered:
                        await tokens.Remove(target, cancellationToken);

                        return;

                    // Out of tries, or FCM asks for a longer wait than a push is worth: retrying sooner than it
                    // allows would only be refused again
                    case PushOutcome.Retry when attempt >= MaxAttempts || result.RetryAfter > MaxDelay:
                        LogGaveUp(Auth.Installations.LogName(target.InstallationId), attempt);

                        return;

                    case PushOutcome.Retry:
                        var delay = result.RetryAfter ?? TimeSpan.FromSeconds(Math.Pow(2, attempt - 1));
                        await Task.Delay(delay < TimeSpan.Zero ? TimeSpan.Zero : delay,
                            time, cancellationToken);

                        break;
                }
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            LogPushFailed(ex, Auth.Installations.LogName(target.InstallationId));
        }
    }

    public override async Task StopAsync(CancellationToken cancellationToken)
    {
        queue.Complete();
        await base.StopAsync(cancellationToken);
    }

    [LoggerMessage(LogLevel.Information, "Push notifications are on, through FCM project {Project}")]
    private partial void LogOn(string project);

    [LoggerMessage(LogLevel.Warning,
        "Push notifications are off: PASSEL_FCM_SERVICE_ACCOUNT_KEY (Push:Fcm:ServiceAccountKey) is not set, so the Android app gets no notifications. Sends and the live feeds work as before (docs/deploying.md)")]
    private partial void LogOff();

    [LoggerMessage(LogLevel.Error,
        "Push notifications are off: PASSEL_FCM_SERVICE_ACCOUNT_KEY is set but can't be used: {Problem}")]
    private partial void LogBadKey(string problem);

    [LoggerMessage(LogLevel.Information,
        "Push notifications are off: Push:Fcm:ServiceAccountKey is not set")]
    private partial void LogOffInDevelopment();

    [LoggerMessage(LogLevel.Warning, "Gave up a push to installation {Installation} after {Attempts} tries: FCM was busy or unreachable")]
    private partial void LogGaveUp(string installation, int attempts);

    [LoggerMessage(LogLevel.Error, "Could not read where to push a new item")]
    private partial void LogNoTargets(Exception exception);

    [LoggerMessage(LogLevel.Error, "A push to installation {Installation} failed")]
    private partial void LogPushFailed(Exception exception, string installation);
}
