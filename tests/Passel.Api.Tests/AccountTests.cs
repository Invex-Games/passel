using System.Net;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using Marten;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Ids;
using Passel.Api.Items;
using Passel.Api.Tests.Infrastructure;
using Passel.Api.Users;

namespace Passel.Api.Tests;

/// <summary>
///     Deleting an account and exporting it (decision 0010): deletion is immediate and complete, frees the account's
///     place under the signup cap (decision 0006) and ends its streams, and the export holds the caller's items only.
/// </summary>
public sealed class AccountTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Deleting_the_account_removes_everything_and_revokes_its_tokens()
    {
        var subject = FakeGoogle.NewSubject();
        using var anonymous = fixture.Api.CreateClient(null);

        // Two installations of the one account, as on two devices
        var phone = await (await SignIn(anonymous, subject)).ReadJson();
        var laptop = await (await SignIn(anonymous, subject)).ReadJson();
        var userId = UserId(phone);
        Assert.Equal(userId, UserId(laptop));

        using var onPhone = fixture.Api.CreateBearerClient(AccessToken(phone));
        using var onLaptop = fixture.Api.CreateBearerClient(AccessToken(laptop));
        Assert.Equal(HttpStatusCode.Created, (await Send(onPhone, "send/note.json")).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await Send(onLaptop, "send/link.json")).StatusCode);

        var id = Guid(userId);
        Assert.Equal(2L, await Count("select count(*) from passel.mt_doc_item where user_id = $1", id));
        Assert.Equal(2L, await Count("select count(*) from passel.installation where user_id = $1", id));

        using var deleted = await Delete(onPhone, userId);
        Assert.Equal(HttpStatusCode.NoContent, deleted.StatusCode);

        // Nothing of the account is left: not the user, its items, or its installations and their token hashes
        Assert.Equal(0L, await Count("select count(*) from passel.mt_doc_user where id = $1", id));
        Assert.Equal(0L, await Count("select count(*) from passel.mt_doc_item where user_id = $1", id));
        Assert.Equal(0L, await Count("select count(*) from passel.installation where user_id = $1", id));
        Assert.Equal(0L, await Count("select count(*) from passel.mt_doc_user where subject = $1", subject));

        // Every installation's tokens stop working at once, not when the access tokens expire
        foreach (var (client, tokens) in new[] { (onPhone, phone), (onLaptop, laptop) })
        {
            Assert.Equal(HttpStatusCode.Unauthorized, (await client.GetAsync("/api/me", Ct)).StatusCode);
            Assert.Equal(HttpStatusCode.Unauthorized, (await client.GetAsync("/api/items", Ct)).StatusCode);
            Assert.Equal(HttpStatusCode.Unauthorized, (await Refresh(anonymous, tokens)).StatusCode);
        }

        // A retry of the delete, after a lost response, finds the caller signed out
        Assert.Equal(HttpStatusCode.Unauthorized, (await Delete(onLaptop, userId)).StatusCode);

        // Signing in again with the same Google account is a new, empty account
        var again = await (await SignIn(anonymous, subject)).ReadJson();
        Assert.NotEqual(userId, UserId(again));

        using var fresh = fixture.Api.CreateBearerClient(AccessToken(again));
        var page = await (await fresh.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(0, page.GetProperty("items").GetArrayLength());
    }

    [Fact]
    public async Task Deleting_one_account_leaves_another_untouched()
    {
        using var anonymous = fixture.Api.CreateClient(null);
        var leaving = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();
        var staying = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();

        using var leaver = fixture.Api.CreateBearerClient(AccessToken(leaving));
        using var stayer = fixture.Api.CreateBearerClient(AccessToken(staying));
        await Send(leaver, "send/note.json");
        var kept = (await (await Send(stayer, "send/link.json")).ReadJson()).GetProperty("id").GetString();

        Assert.Equal(HttpStatusCode.NoContent, (await Delete(leaver, UserId(leaving))).StatusCode);

        // The other user still signs in, refreshes, and has its item and its installation
        Assert.Equal(HttpStatusCode.OK, (await stayer.GetAsync("/api/me", Ct)).StatusCode);
        var page = await (await stayer.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal([kept], page.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("id").GetString()));
        Assert.Equal(1L, await Count("select count(*) from passel.installation where user_id = $1", Guid(UserId(staying))));
        Assert.Equal(HttpStatusCode.OK, (await Refresh(anonymous, staying)).StatusCode);
    }

    [Theory]
    [InlineData(null, null, HttpStatusCode.UnsupportedMediaType)]
    [InlineData("application/json", "{}", HttpStatusCode.BadRequest)]
    [InlineData("application/json", """{ "userId": null }""", HttpStatusCode.BadRequest)]
    [InlineData("application/json", """{ "userId": "not-an-id!" }""", HttpStatusCode.BadRequest)]
    [InlineData("application/json", """{ "userId": "other" }""", HttpStatusCode.BadRequest)]
    [InlineData("application/json", "not json", HttpStatusCode.BadRequest)]
    public async Task A_deletion_that_does_not_name_the_callers_own_account_deletes_nothing(
        string? contentType, string? body, HttpStatusCode expected)
    {
        var user = Users.New();
        using var client = fixture.Api.CreateClient(user);
        await Send(client, "send/note.json");
        var me = await (await client.GetAsync("/api/me", Ct)).ReadJson();

        // "other" stands for another user's real id
        using var otherClient = fixture.Api.CreateClient(Users.New());
        var other = (await (await otherClient.GetAsync("/api/me", Ct)).ReadJson()).GetProperty("id").GetString()!;

        using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me");

        if (body is not null)
            request.Content = new StringContent(body.Replace("\"other\"", $"\"{other}\""), Encoding.UTF8,
                contentType!);

        using var response = await client.SendAsync(request, Ct);

        Assert.Equal(expected, response.StatusCode);

        // A validation problem names the field; a body that can't be read at all has no errors
        if (expected == HttpStatusCode.BadRequest && body is not "not json")
            Assert.Equal(["userId"],
                (await response.ReadJson()).GetProperty("errors").EnumerateObject().Select(p => p.Name));

        // The account and its item are still there, and the same user
        var after = await (await client.GetAsync("/api/me", Ct)).ReadJson();
        Assert.Equal(me.GetProperty("id").GetString(), after.GetProperty("id").GetString());
        Assert.Equal(1, (await (await client.GetAsync("/api/items", Ct)).ReadJson()).GetProperty("items").GetArrayLength());
    }

    [Fact]
    public async Task The_delete_body_fixture_deletes_the_account_it_names()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var id = (await (await client.GetAsync("/api/me", Ct)).ReadJson()).GetProperty("id").GetString()!;
        var body = Fixtures.Text("account/delete.json").Replace("Rb4nT8kWq2Lm9Zx3VcP7sYd", id);

        using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me")
        {
            Content = new StringContent(body, Encoding.UTF8, "application/json"),
        };

        using var response = await client.SendAsync(request, Ct);

        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
        Assert.Equal(0L, await Count("select count(*) from passel.mt_doc_user where id = $1", Guid(id)));
    }

    /// <summary>A database of its own, since the cap counts every account in it.</summary>
    [Fact]
    public async Task A_deleted_accounts_place_frees_up_under_the_cap()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = new ApiFactory(database.Admin, "Development",
            settings: new Dictionary<string, string> { ["Signup:Cap"] = "1" });
        api.StartServer();

        using var anonymous = api.CreateClient(null);
        var first = FakeGoogle.NewSubject();
        var tokens = await (await SignIn(anonymous, first)).ReadJson();

        var waiting = FakeGoogle.NewSubject();
        Assert.Equal(HttpStatusCode.Forbidden, (await SignIn(anonymous, waiting)).StatusCode);

        using var bearer = api.CreateBearerClient(AccessToken(tokens));
        Assert.Equal(HttpStatusCode.NoContent, (await Delete(bearer, UserId(tokens))).StatusCode);

        // The place is free, so the next new sign-in takes it, and then Passel is full again: for the first
        // account's owner too, since signing in again would be a new account
        Assert.Equal(HttpStatusCode.OK, (await SignIn(anonymous, waiting)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await SignIn(anonymous, first)).StatusCode);
    }

    /// <summary>
    ///     Two APIs on one database, as two instances would be: the deletion goes through one, and the stream held
    ///     open on the other ends, while another user's stream there stays open and live.
    /// </summary>
    [Fact]
    public async Task A_deleted_accounts_open_streams_end_on_every_instance_and_others_stay_open()
    {
        await using var other = new ApiFactory(fixture.ConnectionString, "Development");
        other.StartServer();

        var subject = FakeGoogle.NewSubject();
        using var anonymous = fixture.Api.CreateClient(null);
        var leaving = await (await SignIn(anonymous, subject)).ReadJson();
        var staying = await (await SignIn(anonymous, FakeGoogle.NewSubject())).ReadJson();

        using var leaver = fixture.Api.CreateBearerClient(AccessToken(leaving));
        using var stayer = fixture.Api.CreateBearerClient(AccessToken(staying));
        await using var leaverStream = await EventStream.Open(leaver, Ct);
        await using var stayerStream = await EventStream.Open(stayer, Ct);
        Assert.Equal("resync", (await leaverStream.Next()).Name);
        Assert.Equal("resync", (await stayerStream.Next()).Name);

        // Each API signs its own tokens, so the deletion is made with a sign-in on the other instance
        using var otherAnonymous = other.CreateClient(null);
        var elsewhere = await (await SignIn(otherAnonymous, subject)).ReadJson();
        Assert.Equal(UserId(leaving), UserId(elsewhere));

        using var deleter = other.CreateBearerClient(AccessToken(elsewhere));
        Assert.Equal(HttpStatusCode.NoContent, (await Delete(deleter, UserId(elsewhere))).StatusCode);

        // Long before the access token's 15 minutes
        await leaverStream.AssertEnds(TimeSpan.FromSeconds(10));
        using var reopened = await leaver.GetAsync("/api/events", HttpCompletionOption.ResponseHeadersRead, Ct);
        Assert.Equal(HttpStatusCode.Unauthorized, reopened.StatusCode);

        // The other user's stream is still open, and still hears its changes
        Assert.Equal(HttpStatusCode.Created, (await Send(stayer, "send/note.json")).StatusCode);
        Assert.Equal("item-created", (await stayerStream.Next()).Name);
    }

    /// <summary>
    ///     A deletion's notification lost while the listener reconnects: the resync after the reconnect closes the
    ///     streams of accounts that are gone, and resyncs the rest. A database of its own, so that cutting its
    ///     listener's connection disturbs no other test.
    /// </summary>
    [Fact]
    public async Task After_the_listener_reconnects_a_deleted_accounts_stream_ends_and_others_resync()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = new ApiFactory(database.Admin, "Development");
        api.StartServer();

        using var leaver = api.CreateClient(Users.New());
        using var stayer = api.CreateClient(Users.New());
        await using var leaverStream = await EventStream.Open(leaver, Ct);
        await using var stayerStream = await EventStream.Open(stayer, Ct);
        Assert.Equal("resync", (await leaverStream.Next()).Name);
        Assert.Equal("resync", (await stayerStream.Next()).Name);

        // The account goes with no notification, as if it had been sent while the listener was away
        var leaverId = Guid((await (await leaver.GetAsync("/api/me", Ct)).ReadJson()).GetProperty("id").GetString()!);
        await database.Execute(database.Admin, $"delete from passel.mt_doc_user where id = '{leaverId}'");

        await database.Execute(database.Admin,
            "select pg_terminate_backend(pid) from pg_stat_activity where datname = current_database() and query ilike 'LISTEN%'");

        await leaverStream.AssertEnds(TimeSpan.FromSeconds(15));
        Assert.Equal("resync", (await stayerStream.Next(timeout: TimeSpan.FromSeconds(15))).Name);
    }

    [Fact]
    public async Task The_export_holds_the_callers_items_only_newest_first_as_the_fixture_shows()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var otherClient = fixture.Api.CreateClient(Users.New());

        var link = (await (await Send(client, "send/link.json")).ReadJson()).GetProperty("id").GetString();
        await Send(otherClient, "send/note.json");
        var note = (await (await Send(client, "send/note.json")).ReadJson()).GetProperty("id").GetString();
        await Send(otherClient, "send/link.json");

        using var response = await client.GetAsync("/api/me/export", Ct);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);
        Assert.True(response.Headers.CacheControl?.NoStore, "Cache-Control: no-store");
        Assert.Equal("attachment", response.Content.Headers.ContentDisposition?.DispositionType);
        Assert.Matches(@"\Apassel-export-\d{4}-\d{2}-\d{2}\.json\z",
            response.Content.Headers.ContentDisposition?.FileName?.Trim('"') ?? "");

        var export = await response.ReadJson();
        Fixtures.AssertMatches("account/export.json", export, except: ["name", "exportedAt"]);
        Assert.Matches(Fixtures.TimestampPattern(), export.GetProperty("exportedAt").GetString()!);

        var me = await (await client.GetAsync("/api/me", Ct)).ReadJson();
        Assert.Equal(me.GetProperty("id").GetString(), export.GetProperty("user").GetProperty("id").GetString());
        Assert.Equal([note, link], export.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("id").GetString()));
    }

    [Fact]
    public async Task An_export_streams_every_item_past_one_page()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        for (var i = 0; i < 250; i++)
            Assert.Equal(HttpStatusCode.Created, (await Send(client, "send/note.json")).StatusCode);

        var export = await (await client.GetAsync("/api/me/export", Ct)).ReadJson();
        var ids = export.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("id").GetString()).ToList();

        Assert.Equal(250, ids.Count);
        Assert.Equal(250, ids.Distinct().Count());
    }

    [Fact]
    public async Task An_empty_account_exports_no_items()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var export = await (await client.GetAsync("/api/me/export", Ct)).ReadJson();

        Assert.Equal(0, export.GetProperty("items").GetArrayLength());
    }

    [Fact]
    public async Task Export_and_deletion_need_a_signed_in_user()
    {
        using var anonymous = fixture.Api.CreateClient(null);

        Assert.Equal(HttpStatusCode.Unauthorized, (await anonymous.GetAsync("/api/me/export", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await Delete(anonymous, "Rb4nT8kWq2Lm9Zx3VcP7sYd")).StatusCode);
    }

    /// <summary>
    ///     A send or a sign-in authenticated just before the deletion committed reaches the database after it: the
    ///     foreign keys refuse what it writes, so nothing is left behind for an account that is gone.
    /// </summary>
    [Fact]
    public async Task Nothing_can_be_written_for_an_account_once_it_is_deleted()
    {
        var services = fixture.Api.Services;
        var user = await services.GetRequiredService<UserAccounts>().FindOrCreateDevUser(Users.New(), Ct);
        await services.GetRequiredService<AccountDeletion>().Delete(user.Id, Ct);

        Assert.Null(await services.GetRequiredService<Installations>().Create(user.Id, Ct));

        await using var session = services.GetRequiredService<IDocumentStore>().LightweightSession();
        session.Insert(new ItemDocument
        {
            Id = System.Guid.CreateVersion7(),
            UserId = user.Id,
            Kind = ItemKinds.Note,
            CreatedAt = DateTimeOffset.UtcNow,
            Text = "Too late",
        });

        var thrown = await Assert.ThrowsAnyAsync<Exception>(() => session.SaveChangesAsync(Ct));
        Assert.Contains(Flatten(thrown), e => e is PostgresException { SqlState: PostgresErrorCodes.ForeignKeyViolation });

        // A sign-in that found the user before the deletion keeps its name current with an update, which must not
        // bring the account back. UserAccounts relies on this exception to carry on to the refused installation
        await using var update = services.GetRequiredService<IDocumentStore>().LightweightSession();
        user.Name = "Renamed";
        update.Update(user);
        await Assert.ThrowsAsync<Marten.Exceptions.NonExistentDocumentException>(() => update.SaveChangesAsync(Ct));
        Assert.Null(await services.GetRequiredService<UserAccounts>().Find(user.Id, Ct));
    }

    /// <summary>Production, on the API's own data-only role, so a missing privilege can't hide behind a superuser.</summary>
    [Fact]
    public async Task Deletion_and_export_work_on_the_APIs_own_role()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        await using var production = new ApiFactory(database.Api, "Production");
        production.StartServer();

        // Production can't reach the fake Google over http, so the tokens are made as a sign-in would make them
        var services = production.Services;
        var user = await services.GetRequiredService<UserAccounts>()
            .FindOrCreateSignedInUser(new(FakeGoogle.Issuer, FakeGoogle.NewSubject(), "Prod User"), Ct) ??
                   throw new InvalidOperationException("The signup cap refused the user");

        var (sessionId, _) = (await services.GetRequiredService<Installations>().Create(user.Id, Ct))!.Value;
        var publicId = services.GetRequiredService<PublicIds>().Encode(user.Id);
        using var bearer = production.CreateBearerClient(services.GetRequiredService<AccessTokens>().Issue(publicId, sessionId));

        Assert.Equal(HttpStatusCode.Created, (await Send(bearer, "send/note.json")).StatusCode);
        Assert.Equal(1, (await (await bearer.GetAsync("/api/me/export", Ct)).ReadJson()).GetProperty("items").GetArrayLength());
        Assert.Equal(HttpStatusCode.NoContent, (await Delete(bearer, publicId)).StatusCode);

        foreach (var table in new[] { "mt_doc_user", "mt_doc_item", "installation" })
            Assert.Equal(["0"], await database.Query(database.Admin, $"select count(*)::text from passel.{table}"));
    }

    private static IEnumerable<Exception> Flatten(Exception? ex)
    {
        for (; ex is not null; ex = ex.InnerException)
            yield return ex;
    }

    private static async Task<HttpResponseMessage> Delete(HttpClient client, string? userId)
    {
        using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me")
        {
            Content = JsonContent.Create(new { userId }),
        };

        return await client.SendAsync(request, Ct);
    }

    private static async Task<HttpResponseMessage> Send(HttpClient client, string fixture)
    {
        using var content = new StringContent(Fixtures.Text(fixture), Encoding.UTF8, "application/json");

        return await client.PostAsync("/api/items", content, Ct);
    }

    private static Task<HttpResponseMessage> SignIn(HttpClient client, string subject)
    {
        var nonce = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));
        var idToken = FakeGoogle.IdToken(subject, nonce);

        return client.PostAsJsonAsync("/api/auth/google", new { idToken, nonce }, Ct);
    }

    private static Task<HttpResponseMessage> Refresh(HttpClient client, JsonElement tokens) =>
        client.PostAsJsonAsync("/api/auth/refresh", new { refreshToken = tokens.GetProperty("refreshToken").GetString() },
            Ct);

    private static string AccessToken(JsonElement tokens) => tokens.GetProperty("accessToken").GetString()!;

    private static string UserId(JsonElement tokens) => tokens.GetProperty("user").GetProperty("id").GetString()!;

    private Guid Guid(string publicId) =>
        fixture.Api.Services.GetRequiredService<PublicIds>().TryDecode(publicId, out var id)
            ? id
            : throw new InvalidOperationException($"{publicId} isn't a user id");

    private async Task<long> Count(string sql, object value)
    {
        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);
        await using var command = new NpgsqlCommand(sql, connection);
        command.Parameters.Add(new() { Value = value });

        return Convert.ToInt64(await command.ExecuteScalarAsync(Ct));
    }
}
