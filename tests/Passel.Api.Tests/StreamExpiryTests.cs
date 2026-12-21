using Passel.Api.Events;

namespace Passel.Api.Tests;

/// <summary>
///     The timer that ends an event stream when its access token expires, on a clock and a timer the test drives, so it
///     can fire the timer early, on time and late. It checks the cancellation that ends the stream; the stream itself is
///     <see cref="AuthTests" />' <c>An_event_stream_ends_when_its_access_token_expires</c>.
/// </summary>
public sealed class StreamExpiryTests
{
    private static readonly DateTimeOffset ExpiresAt = new(2026, 12, 21, 12, 15, 0, TimeSpan.Zero);

    [Fact]
    public void The_timer_is_armed_for_the_time_left_and_ends_the_stream_only_once_the_clock_is_past_the_expiry()
    {
        var time = new DrivenTime(ExpiresAt - TimeSpan.FromMinutes(15));
        using var expired = new CancellationTokenSource();
        using var timer = EventEndpoints.CancelAfterExpiry(expired, ExpiresAt, time);

        var fake = Assert.Single(time.Timers);
        Assert.Equal(TimeSpan.FromMinutes(15), fake.Due);

        // Early, by a millisecond: as a real timer can be. It waits again for what is left
        time.Now = ExpiresAt - TimeSpan.FromMilliseconds(1);
        fake.Fire();
        Assert.False(expired.IsCancellationRequested);
        Assert.Equal(TimeSpan.FromMilliseconds(2), fake.Due);

        // Exactly at the expiry: the token is still valid at this instant, so the stream goes on
        time.Now = ExpiresAt;
        fake.Fire();
        Assert.False(expired.IsCancellationRequested);
        Assert.Equal(TimeSpan.FromMilliseconds(1), fake.Due);

        // A tick past it: the token has expired, and the stream ends
        time.Now = ExpiresAt + TimeSpan.FromTicks(1);
        fake.Fire();
        Assert.True(expired.IsCancellationRequested);
    }

    [Fact]
    public void A_token_already_expired_arms_the_timer_at_once_and_it_ends_the_stream()
    {
        var time = new DrivenTime(ExpiresAt + TimeSpan.FromSeconds(1));
        using var expired = new CancellationTokenSource();
        using var timer = EventEndpoints.CancelAfterExpiry(expired, ExpiresAt, time);

        var fake = Assert.Single(time.Timers);
        Assert.Equal(TimeSpan.Zero, fake.Due);
        Assert.False(expired.IsCancellationRequested);

        fake.Fire();
        Assert.True(expired.IsCancellationRequested);
    }

    /// <summary>A clock the test sets, whose timers fire only when the test fires them.</summary>
    private sealed class DrivenTime(DateTimeOffset start) : TimeProvider
    {
        public DateTimeOffset Now { get; set; } = start;

        public List<DrivenTimer> Timers { get; } = [];

        public override DateTimeOffset GetUtcNow() => Now;

        public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
        {
            var timer = new DrivenTimer(callback, state, dueTime);
            Timers.Add(timer);

            return timer;
        }
    }

    /// <summary>A timer that records when it was last set to fire, and fires when the test says.</summary>
    private sealed class DrivenTimer(TimerCallback callback, object? state, TimeSpan dueTime) : ITimer
    {
        /// <summary>The delay it was last armed with; <see cref="Timeout.InfiniteTimeSpan" /> when it is not armed.</summary>
        public TimeSpan Due { get; private set; } = dueTime;

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            Due = dueTime;

            return true;
        }

        /// <summary>Fires the timer as if its delay had passed. It must be armed.</summary>
        public void Fire()
        {
            Assert.NotEqual(Timeout.InfiniteTimeSpan, Due);
            Due = Timeout.InfiniteTimeSpan;
            callback(state);
        }

        public void Dispose() => Due = Timeout.InfiniteTimeSpan;

        public ValueTask DisposeAsync()
        {
            Dispose();

            return ValueTask.CompletedTask;
        }
    }
}
