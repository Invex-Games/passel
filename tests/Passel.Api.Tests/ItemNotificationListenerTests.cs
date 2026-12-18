using Microsoft.AspNetCore.Http.Json;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Options;
using Npgsql;
using Passel.Api.Events;
using Passel.Api.Ids;

namespace Passel.Api.Tests;

public sealed class ItemNotificationListenerTests
{
    [Fact]
    public async Task Stopping_after_it_was_disposed_does_nothing()
    {
        // Nothing listens on port 1, so the listener fails to connect and keeps retrying in the background: its loops
        // are running when it is disposed, as they are when a test host shuts down
        await using var dataSource = NpgsqlDataSource.Create("Host=127.0.0.1;Port=1;Timeout=1");
        var listener = new ItemNotificationListener(
            dataSource,
            store: null!,
            new EventHub(NullLogger<EventHub>.Instance),
            new PublicIds("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"),
            Options.Create(new JsonOptions()),
            NullLogger<ItemNotificationListener>.Instance);

        await listener.StartAsync(TestContext.Current.CancellationToken);

        // The service provider can dispose the listener before the host stops it
        await listener.DisposeAsync();
        await listener.StopAsync(TestContext.Current.CancellationToken);

        // Disposing again does nothing too
        await listener.DisposeAsync();
    }
}
