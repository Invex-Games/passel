using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

public sealed class EventTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task A_stream_starts_with_retry_and_resync_as_the_fixture_shows()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        await using var stream = await EventStream.Open(client, Ct);

        Assert.Equal(HttpStatusCode.OK, stream.Response.StatusCode);
        Assert.Equal("text/event-stream", stream.Response.Content.Headers.ContentType?.MediaType);
        Assert.True(stream.Response.Headers.CacheControl?.NoStore, "Cache-Control: no-store");
        Assert.Null(stream.Response.Content.Headers.ContentEncoding.FirstOrDefault());

        var first = await stream.Next();

        // Byte for byte the first frame of the README's example stream
        var example = Fixtures.Text("events/stream.txt");
        Assert.Equal(example[..(example.IndexOf("\n\n", StringComparison.Ordinal) + 2)], first.Raw);
        Assert.Equal("3000", first.Retry);
        Assert.Equal("resync", first.Name);
        Fixtures.AssertMatches("events/resync.json", JsonDocument.Parse(first.Data).RootElement);
    }

    [Fact]
    public async Task Creates_and_deletes_reach_every_open_stream_of_the_user_live()
    {
        var user = Users.New();
        using var first = fixture.Api.CreateClient(user);
        using var second = fixture.Api.CreateClient(user);
        using var sender = fixture.Api.CreateClient(user);

        await using var a = await EventStream.Open(first, Ct);
        await using var b = await EventStream.Open(second, Ct);
        Assert.Equal("resync", (await a.Next()).Name);
        Assert.Equal("resync", (await b.Next()).Name);

        using var body = new StringContent(Fixtures.Text("send/note.json"), Encoding.UTF8, "application/json");
        using var sent = await sender.PostAsync("/api/items", body, Ct);

        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
        var item = await sent.ReadJson();
        var id = item.GetProperty("id").GetString();

        foreach (var stream in new[] { a, b })
        {
            var created = await stream.Next();
            Assert.Equal("item-created", created.Name);
            Assert.DoesNotContain('\n', created.Data);

            // The same shape as a list entry, and the same item as the send response
            Fixtures.AssertMatches("items/note.json", JsonDocument.Parse(created.Data).RootElement);
            Assert.Equal(item.GetRawText(), JsonDocument.Parse(created.Data).RootElement.GetRawText());
        }

        Assert.Equal(HttpStatusCode.NoContent, (await sender.DeleteAsync($"/api/items/{id}", Ct)).StatusCode);

        foreach (var stream in new[] { a, b })
        {
            var deleted = await stream.Next();
            Assert.Equal("item-deleted", deleted.Name);

            var data = JsonDocument.Parse(deleted.Data).RootElement;
            Fixtures.AssertMatches("events/item-deleted.json", data);
            Assert.Equal(id, data.GetProperty("id").GetString());
        }
    }

    [Fact]
    public async Task A_note_far_larger_than_a_notification_payload_arrives_whole()
    {
        var user = Users.New();
        using var client = fixture.Api.CreateClient(user);
        await using var stream = await EventStream.Open(client, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);

        var text = string.Concat(Enumerable.Repeat("line\n", 13_000));

        using var body = new StringContent(JsonSerializer.Serialize(new { kind = "note", text }), Encoding.UTF8,
            "application/json");

        using var sent = await client.PostAsync("/api/items", body, Ct);

        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);

        var created = await stream.Next();
        Assert.Equal("item-created", created.Name);
        Assert.Equal(text, JsonDocument.Parse(created.Data).RootElement.GetProperty("text").GetString());
    }

    [Fact]
    public async Task Events_arrive_in_the_order_the_changes_were_made()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        await using var stream = await EventStream.Open(client, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);

        var ids = new List<string>();

        for (var i = 0; i < 5; i++)
        {
            using var body = new StringContent($$"""{"kind":"note","text":"note {{i}}"}""", Encoding.UTF8,
                "application/json");

            using var sent = await client.PostAsync("/api/items", body, Ct);

            ids.Add((await sent.ReadJson()).GetProperty("id").GetString()!);
        }

        foreach (var id in ids)
        {
            var created = await stream.Next();
            Assert.Equal("item-created", created.Name);
            Assert.Equal(id, JsonDocument.Parse(created.Data).RootElement.GetProperty("id").GetString());
        }

        // Only now: the listener skips a creation whose item is already gone, so deleting earlier would race it
        await client.DeleteAsync($"/api/items/{ids[2]}", Ct);

        var deleted = await stream.Next();
        Assert.Equal("item-deleted", deleted.Name);
        Assert.Equal(ids[2], JsonDocument.Parse(deleted.Data).RootElement.GetProperty("id").GetString());
    }

    [Fact]
    public async Task Another_users_stream_hears_nothing()
    {
        using var owner = fixture.Api.CreateClient(Users.New());
        using var other = fixture.Api.CreateClient(Users.New());
        await using var stream = await EventStream.Open(other, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);

        using var body = new StringContent(Fixtures.Text("send/link.json"), Encoding.UTF8, "application/json");
        using var sent = await owner.PostAsync("/api/items", body, Ct);

        var id = (await sent.ReadJson()).GetProperty("id").GetString();
        await owner.DeleteAsync($"/api/items/{id}", Ct);

        await stream.AssertQuiet(TimeSpan.FromSeconds(1));
    }

    [Fact]
    public async Task A_quiet_stream_gets_a_ping()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        await using var stream = await EventStream.Open(client, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);

        var watch = Stopwatch.StartNew();
        var ping = await stream.Next(includePings: true, timeout: ApiFactory.PingInterval * 3);

        Assert.Equal("ping", ping.Name);
        Fixtures.AssertMatches("events/ping.json", JsonDocument.Parse(ping.Data).RootElement);
        Assert.True(watch.Elapsed >= ApiFactory.PingInterval * 0.8, $"The ping came after only {watch.Elapsed}");
    }

    [Fact]
    public async Task Stopping_the_server_ends_open_streams_at_once()
    {
        var server = new ApiFactory(fixture.ConnectionString, "Development");
        server.StartServer();
        using var client = server.CreateClient(Users.New());
        await using var stream = await EventStream.Open(client, Ct);
        Assert.Equal("resync", (await stream.Next()).Name);

        var watch = Stopwatch.StartNew();
        await server.DisposeAsync();

        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(10), $"Stopping took {watch.Elapsed}");
        await stream.AssertEnds(TimeSpan.FromSeconds(5));
    }
}
