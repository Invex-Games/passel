using Microsoft.Extensions.Logging.Abstractions;
using Passel.Api.Events;

namespace Passel.Api.Tests;

public sealed class EventHubTests
{
    [Fact]
    public void A_stream_that_falls_behind_is_cancelled_not_left_to_drain()
    {
        var hub = new EventHub(NullLogger<EventHub>.Instance);
        var userId = Guid.NewGuid();
        using var slow = hub.Subscribe(userId);
        using var other = hub.Subscribe(Guid.NewGuid());

        // Nobody reads: the queue fills, and the next event overflows it
        for (var i = 0; i < 256; i++)
            hub.Publish(userId, ServerEvent.Ping);

        Assert.False(slow.Overflowed.IsCancellationRequested);

        hub.Publish(userId, ServerEvent.Ping);

        Assert.True(slow.Overflowed.IsCancellationRequested);
        Assert.False(other.Overflowed.IsCancellationRequested);
    }

    [Fact]
    public void Publishing_after_a_stream_ended_does_nothing()
    {
        var hub = new EventHub(NullLogger<EventHub>.Instance);
        var userId = Guid.NewGuid();
        var subscription = hub.Subscribe(userId);
        subscription.Dispose();

        hub.Publish(userId, ServerEvent.Ping);
        hub.PublishToAll(ServerEvent.Resync);

        Assert.False(hub.HasSubscribers(userId));
    }
}
