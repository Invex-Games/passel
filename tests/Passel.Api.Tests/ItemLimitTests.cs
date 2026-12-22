using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Marten;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Npgsql;
using Passel.Api.Items;
using Passel.Api.Tests.Infrastructure;
using static Passel.Api.Tests.FileTests;

namespace Passel.Api.Tests;

/// <summary>
///     The most items a user may keep (decision 0020): the last one fits and the next is refused, of any kind and however
///     many come at once, and deleting one makes room for one.
/// </summary>
public sealed class ItemLimitTests(ApiFixture fixture)
{
    private const string Setting = "Items:MaxPerUser";

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Theory]
    [InlineData(ItemKinds.Note)]
    [InlineData(ItemKinds.Link)]
    [InlineData(ItemKinds.File)]
    public async Task The_last_item_fits_and_the_next_is_refused_until_one_is_deleted(string kind)
    {
        await using var api = StartWithLimit(3);
        using var client = api.CreateClient(Users.New());

        // Uploaded while there was still room. An upload that waits to be sent isn't an item
        var last = await Prepare(client, kind);
        var next = await Prepare(client, kind);
        var first = await Created(await SendAny(client, new { kind = "note", text = "first" }));
        await Created(await SendAny(client, new { kind = "link", url = "https://example.com/" }));

        await Created(await SendAny(client, last));

        // A file that is refused leaves its upload waiting, however often it is tried
        await AssertRefused(await SendAny(client, next));
        await AssertRefused(await SendAny(client, next));
        Assert.Equal(3, await Count(client));

        Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{Id(first)}", Ct)).StatusCode);
        await Created(await SendAny(client, next));
        await AssertRefused(await SendAny(client, new { kind = "note", text = "one too many" }));
        Assert.Equal(3, await Count(client));
    }

    /// <summary>The number itself, on the API as it is, and the words clients show.</summary>
    [Fact]
    public async Task A_user_may_keep_10_000_items_and_the_refusal_is_the_contracts()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var other = fixture.Api.CreateClient(Users.New());
        var upload = Id(await (await Upload(client, [1])).ReadJson());
        await Seed(await UserId(fixture.Api, client), 9_999);

        await Created(await SendAny(client, new { kind = "note", text = "the 10,000th" }));

        using (var refused = await SendAny(client, new { kind = "note", text = "the 10,001st" }))
        {
            Assert.Equal(HttpStatusCode.Conflict, refused.StatusCode);
            Assert.Equal("application/problem+json", refused.Content.Headers.ContentType?.MediaType);
            Fixtures.AssertMatches("problems/too-many-items.json", await refused.ReadJson());
        }

        using (var refused = await Upload(client, [1]))
        {
            Assert.Equal(HttpStatusCode.Conflict, refused.StatusCode);
            Fixtures.AssertMatches("problems/too-many-items.json", await refused.ReadJson());
        }

        using (var refused = await Send(client, upload, "a.txt"))
            Fixtures.AssertMatches("problems/too-many-items.json", await refused.ReadJson());

        // Everyone has a limit of their own
        await Created(await SendAny(other, new { kind = "note", text = "someone else's" }));
        await SendFile(other, [1], "a.txt");
    }

    [Fact]
    public async Task A_user_who_is_over_the_limit_already_keeps_everything_and_is_only_refused_more()
    {
        var user = Users.New();
        using var before = fixture.Api.CreateClient(user);
        List<string> ids = [];

        for (var i = 0; i < 4; i++)
            ids.Add(Id(await Created(await SendAny(before, new { kind = "note", text = $"{i}" }))));

        await using var api = StartWithLimit(2);
        using var client = api.CreateClient(user);

        // Room comes only once the user is under the limit, not at the first deletion
        foreach (var id in ids[..3])
        {
            await AssertRefused(await SendAny(client, new { kind = "note", text = "more" }));
            await AssertRefused(await Upload(client, [1]));
            Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{id}", Ct)).StatusCode);
        }

        Assert.Equal(1, await Count(client));
        await Created(await SendAny(client, new { kind = "note", text = "more" }));
    }

    /// <summary>
    ///     An answer that was lost is asked for again by sending the same upload. The clients take a 400 for its
    ///     <c>uploadId</c> to mean that the first send arrived, so the limit that send reached mustn't hide it.
    /// </summary>
    [Fact]
    public async Task Sending_the_last_file_again_says_that_its_upload_was_sent_and_not_that_the_limit_is_reached()
    {
        await using var api = StartWithLimit(1);
        using var client = api.CreateClient(Users.New());
        var upload = Id(await (await Upload(client, [1])).ReadJson());
        await Created(await Send(client, upload, "a.txt"));

        foreach (var id in new[] { upload, "not-an-id!" })
        {
            using var again = await Send(client, id, "a.txt");
            Assert.Equal(HttpStatusCode.BadRequest, again.StatusCode);
            Assert.Equal(["uploadId"], (await again.ReadJson()).GetProperty("errors").EnumerateObject().Select(p => p.Name));
        }
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task An_upload_at_the_limit_is_refused_before_any_of_it_is_sent(bool lengthDeclared)
    {
        await using var api = StartWithLimit(1);
        var user = Users.New();
        using var client = api.CreateClient(user);
        var item = await Created(await SendAny(client, new { kind = "note", text = "the only one" }));

        await using (var upload = await RawUpload.Start(api, user, lengthDeclared ? 100 * 1024 * 1024 : null))
        {
            var (status, rest) = await upload.Response();
            Assert.Equal(409, status);
            Assert.Contains(ItemLimit.ProblemType, rest);
        }

        Assert.Empty(Kept(api));
        Assert.Empty(Temps(api));

        await client.DeleteAsync($"/api/items/{Id(item)}", Ct);
        await SendFile(client, [1], "fits.txt");
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Sends_at_once_stop_at_exactly_the_limit(bool onTwoInstances)
    {
        const int limit = 7;
        using var logs = new CapturedLogs();
        await using var api = StartWithLimit(limit, logs);
        await using var second = onTwoInstances ? StartWithLimit(limit, logs) : null;

        for (var round = 0; round < 10; round++)
        {
            var user = Users.New();
            using var one = api.CreateClient(user);
            using var two = (second ?? api).CreateClient(user);
            List<object> bodies = [];

            for (var i = 0; i < 6; i++)
            {
                bodies.Add(await Prepare(one, ItemKinds.File));
                bodies.Add(await Prepare(one, ItemKinds.Note));
                bodies.Add(await Prepare(one, ItemKinds.Link));
            }

            var answers = await Task.WhenAll(bodies.Select((body, i) => Task.Run(() => SendAny(i % 2 == 0 ? one : two, body), Ct)));

            Assert.Equal(limit, answers.Count(a => a.StatusCode == HttpStatusCode.Created));

            foreach (var refused in answers.Where(a => a.StatusCode != HttpStatusCode.Created))
                await AssertRefused(refused);

            Assert.Equal(limit, await Count(one));
        }

        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task Sends_that_race_deletions_never_pass_the_limit_and_never_fail()
    {
        const int limit = 6;
        using var logs = new CapturedLogs();
        await using var api = StartWithLimit(limit, logs);

        for (var round = 0; round < 10; round++)
        {
            using var client = api.CreateClient(Users.New());
            var uploads = await Task.WhenAll(Enumerable.Range(0, 3).Select(_ => Prepare(client, ItemKinds.File)));
            List<string> ids = [];

            for (var i = 0; i < limit; i++)
                ids.Add(Id(i % 2 == 0
                    ? await SendFile(client, [1], "old.txt")
                    : await Created(await SendAny(client, new { kind = "note", text = "old" }))));

            var deletions = ids[..3].Select(id => Task.Run(() => client.DeleteAsync($"/api/items/{id}", Ct), Ct)).ToList();
            var sends = uploads.Concat(Enumerable.Range(0, 3).Select(i => (object)new { kind = "note", text = $"{i}" }))
                .Select(body => Task.Run(() => SendAny(client, body), Ct)).ToList();

            Assert.All(await Task.WhenAll(deletions), a => Assert.Equal(HttpStatusCode.NoContent, a.StatusCode));
            var answers = await Task.WhenAll(sends);
            var created = answers.Count(a => a.StatusCode == HttpStatusCode.Created);

            foreach (var refused in answers.Where(a => a.StatusCode != HttpStatusCode.Created))
                await AssertRefused(refused);

            // Three places came free, and each send took one if it came after a deletion
            Assert.InRange(created, 0, 3);
            Assert.Equal(limit - 3 + created, await Count(client));
        }

        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    /// <summary>
    ///     A send that was authenticated just before the account was deleted, and reaches the database after it. The test
    ///     holds the user's row as the deletion does until the send waits for it, so the order is certain.
    /// </summary>
    [Theory]
    [InlineData(ItemKinds.Note)]
    [InlineData(ItemKinds.Link)]
    [InlineData(ItemKinds.File)]
    public async Task A_send_that_waits_for_the_accounts_deletion_answers_401(string kind)
    {
        // Signed in with Google: the development scheme would make the user again
        using var user = await SignedIn.As(fixture.Api, FakeGoogle.NewSubject());
        var userId = await UserId(fixture.Api, user.Client);
        var body = await Prepare(user.Client, kind);

        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);
        await using var transaction = await connection.BeginTransactionAsync(Ct);
        await SchemaDatabase.Execute(connection, $"select from passel.mt_doc_user where id = '{userId}' for update");

        var sending = Task.Run(() => SendAny(user.Client, body), Ct);
        await WaitForBlockedBy(connection.ProcessID);
        await SchemaDatabase.Execute(connection, $"delete from passel.mt_doc_user where id = '{userId}'");
        await transaction.CommitAsync(Ct);

        Assert.Equal(HttpStatusCode.Unauthorized, (await sending).StatusCode);
        Assert.Equal(0, await Stored(userId));
    }

    [Fact]
    public async Task Sends_that_race_the_accounts_deletion_are_stored_or_answer_401_and_leave_nothing()
    {
        using var logs = new CapturedLogs();
        await using var api = StartWithLimit(4, logs);

        for (var round = 0; round < 10; round++)
        {
            using var user = await SignedIn.As(api, FakeGoogle.NewSubject());
            var userId = await UserId(api, user.Client);
            List<object> bodies = [];

            for (var i = 0; i < 3; i++)
                foreach (var kind in new[] { ItemKinds.File, ItemKinds.Note, ItemKinds.Link })
                    bodies.Add(await Prepare(user.Client, kind));

            var sends = bodies.Select(body => Task.Run(() => SendAny(user.Client, body), Ct)).ToList();

            var deletion = Task.Run(async () =>
            {
                using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me")
                {
                    Content = JsonContent.Create(new { userId = user.UserId }),
                };

                return await user.Client.SendAsync(request, Ct);
            }, Ct);

            Assert.Equal(HttpStatusCode.NoContent, (await deletion).StatusCode);

            // The limit is lower than the sends are many, so some are refused for that before the deletion
            Assert.All(await Task.WhenAll(sends), a => Assert.True(
                a.StatusCode is HttpStatusCode.Created or HttpStatusCode.Conflict or HttpStatusCode.Unauthorized, $"{a.StatusCode}"));

            Assert.Equal(0, await Stored(userId));
        }

        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    private ApiFactory StartWithLimit(int limit, CapturedLogs? logs = null) =>
        Start(fixture.ConnectionString, new() { [Setting] = $"{limit}" }, logs);

    /// <summary>The body of a send of this kind, whose file is uploaded already.</summary>
    private static async Task<object> Prepare(HttpClient client, string kind)
    {
        switch (kind)
        {
            case ItemKinds.Note:
                return new { kind, text = "Pick up milk" };

            case ItemKinds.Link:
                return new { kind, url = "https://example.com/article?id=42" };

            default:
                using (var uploaded = await Upload(client, [1, 2, 3]))
                {
                    Assert.Equal(HttpStatusCode.Created, uploaded.StatusCode);

                    return new { kind, uploadId = Id(await uploaded.ReadJson()), name = "a.txt" };
                }
        }
    }

    private static Task<HttpResponseMessage> SendAny(HttpClient client, object body) =>
        client.PostAsJsonAsync("/api/items", body, Ct);

    private static async Task<JsonElement> Created(HttpResponseMessage response)
    {
        using (response)
        {
            Assert.True(response.StatusCode == HttpStatusCode.Created,
                $"Expected 201, got {(int)response.StatusCode}: {await response.Content.ReadAsStringAsync(Ct)}");

            return await response.ReadJson();
        }
    }

    /// <summary>The refusal, whose detail gives the limit, which these tests lower.</summary>
    private static async Task AssertRefused(HttpResponseMessage response)
    {
        using (response)
        {
            Assert.True(response.StatusCode == HttpStatusCode.Conflict,
                $"Expected 409, got {(int)response.StatusCode}: {await response.Content.ReadAsStringAsync(Ct)}");

            Fixtures.AssertMatches("problems/too-many-items.json", await response.ReadJson(), "detail");
        }
    }

    /// <summary>How many items the feed has, for the few a test sends.</summary>
    private static async Task<int> Count(HttpClient client) =>
        (await (await client.GetAsync("/api/items?limit=100", Ct)).ReadJson()).GetProperty("items").GetArrayLength();

    /// <summary>Stores notes for a user without sending them.</summary>
    private Task Seed(Guid userId, int count) =>
        fixture.Api.Services.GetRequiredService<IDocumentStore>().BulkInsertAsync(
            Enumerable.Range(0, count).Select(i => new ItemDocument
            {
                Id = Guid.CreateVersion7(),
                UserId = userId,
                Kind = ItemKinds.Note,
                CreatedAt = DateTimeOffset.UtcNow,
                Text = $"Note {i}",
            }).ToList(), cancellation: Ct);

    private async Task<long> Stored(Guid userId)
    {
        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);
        await using var command = new NpgsqlCommand("select count(*) from passel.mt_doc_item where user_id = $1", connection);
        command.Parameters.Add(new() { Value = userId });

        return (long)(await command.ExecuteScalarAsync(Ct))!;
    }

    /// <summary>Waits until something waits for a lock that this backend holds.</summary>
    private async Task WaitForBlockedBy(int processId)
    {
        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);
        await using var command = new NpgsqlCommand(
            "select exists (select from pg_stat_activity where $1 = any(pg_blocking_pids(pid)))", connection);
        command.Parameters.Add(new() { Value = processId });

        var deadline = DateTime.UtcNow.AddSeconds(15);

        while (!(bool)(await command.ExecuteScalarAsync(Ct))!)
        {
            Assert.True(DateTime.UtcNow < deadline, "Nothing waited for the lock within 15 seconds");
            await Task.Delay(20, Ct);
        }
    }
}
