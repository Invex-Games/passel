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

        Assert.False(slow.Closed.IsCancellationRequested);

        hub.Publish(userId, ServerEvent.Ping);

        Assert.True(slow.Closed.IsCancellationRequested);
        Assert.False(other.Closed.IsCancellationRequested);
    }

    [Fact]
    public void Closing_a_users_streams_cancels_them_without_draining_and_leaves_others_alone()
    {
        var hub = new EventHub(NullLogger<EventHub>.Instance);
        var userId = Guid.NewGuid();
        using var first = hub.Subscribe(userId);
        using var second = hub.Subscribe(userId);
        using var other = hub.Subscribe(Guid.NewGuid());

        hub.Publish(userId, ServerEvent.Ping);
        Assert.Equal(2, hub.SubscribedUsers().Length);

        hub.Close(userId);

        // Cancelled, so a write in progress stops, and complete, so nothing more is queued
        Assert.All([first, second], s => Assert.True(s.Closed.IsCancellationRequested));
        hub.Publish(userId, ServerEvent.Ping);
        Assert.Equal(1, first.Reader.Count);
        Assert.False(other.Closed.IsCancellationRequested);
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
