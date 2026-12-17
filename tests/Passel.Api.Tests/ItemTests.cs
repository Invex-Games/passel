using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

public sealed class ItemTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Theory]
    [InlineData("send/note.json", "items/note.json")]
    [InlineData("send/note-multiline.json", "items/note-multiline.json")]
    [InlineData("send/note-kind-last.json", "items/note.json")]
    [InlineData("send/link.json", "items/link.json")]
    [InlineData("send/link-without-title.json", "items/link-without-title.json")]
    public async Task A_send_answers_201_with_the_item_and_its_location(string send, string item)
    {
        using var client = fixture.Api.CreateClient(Users.New());

        using var response = await client.PostAsync("/api/items", Json(Fixtures.Text(send)), Ct);

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);

        var body = await response.ReadJson();
        Fixtures.AssertMatches(item, body);

        var id = body.GetProperty("id").GetString();
        Assert.Equal($"/api/items/{id}", response.Headers.Location?.OriginalString);

        // The same item, from its location and from the feed
        Fixtures.AssertMatches(item, await (await client.GetAsync($"/api/items/{id}", Ct)).ReadJson());
        Assert.Equal(body.GetRawText(), (await (await client.GetAsync($"/api/items/{id}", Ct)).ReadJson()).GetRawText());

        var page = await (await client.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(body.GetRawText(), page.GetProperty("items")[0].GetRawText());
    }

    [Fact]
    public async Task Item_properties_come_in_the_order_of_the_contracts_examples()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        var note = await Send(client, JsonSerializer.Deserialize<JsonElement>(Fixtures.Text("send/note.json")));
        var link = await Send(client, JsonSerializer.Deserialize<JsonElement>(Fixtures.Text("send/link.json")));

        Assert.Equal(["kind", "id", "createdAt", "text"], note.EnumerateObject().Select(p => p.Name));
        Assert.Equal(["kind", "id", "createdAt", "url", "title"], link.EnumerateObject().Select(p => p.Name));
    }

    [Fact]
    public async Task Text_is_stored_exactly_as_sent()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        // Surrounding whitespace, CRLF, an accent, an astral character, U+FEFF and U+2028
        const string text = "  h\u00e9llo\r\n\tworld \uD83C\uDF89\uFEFF\u2028  ";
        var sent = await Send(client, new { kind = "note", text });

        Assert.Equal(text, sent.GetProperty("text").GetString());

        var fetched = await (await client.GetAsync($"/api/items/{sent.GetProperty("id").GetString()}", Ct)).ReadJson();
        Assert.Equal(text, fetched.GetProperty("text").GetString());
    }

    [Fact]
    public async Task The_longest_note_title_and_url_are_accepted_and_one_more_is_not()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        await Send(client, new { kind = "note", text = new string('a', 65_536) });
        await Send(client, new { kind = "note", text = new string('é', 65_536) });

        var longUrl = "https://example.com/" + new string('a', 2_048 - 20);
        Assert.Equal(2_048, longUrl.Length);
        await Send(client, new { kind = "link", url = longUrl, title = new string('t', 256) });

        await AssertRejected(client, new { kind = "note", text = new string('a', 65_537) }, "text");
        await AssertRejected(client, new { kind = "link", url = longUrl + "a" }, "url");
        await AssertRejected(client, new { kind = "link", url = longUrl, title = new string('t', 257) }, "title");
    }

    [Fact]
    public async Task Text_that_PostgreSQL_cannot_store_is_refused_not_a_server_error()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        await AssertRejected(client, new { kind = "note", text = "a\0b" }, "text");
    }

    [Fact]
    public async Task Unknown_properties_are_ignored_and_a_null_title_is_the_same_as_none()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        var sent = await Send(client,
            new { kind = "link", url = "https://example.com/", title = (string?)null, device = "phone", extra = new[] { 1 } });

        Fixtures.AssertMatches("items/link-without-title.json", sent);
    }

    [Fact]
    public async Task Every_rejected_send_in_the_fixture_gets_its_status()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var cases = Fixtures.Json("send/rejected.json").GetProperty("cases");

        foreach (var c in cases.EnumerateArray())
        {
            var name = c.GetProperty("name").GetString();
            var body = c.TryGetProperty("rawBody", out var raw) ? raw.GetString()! : c.GetProperty("body").GetRawText();

            using var content = new ByteArrayContent(Encoding.UTF8.GetBytes(body));

            if (!c.TryGetProperty("contentType", out var contentType))
                content.Headers.ContentType = new("application/json");
            else if (contentType.ValueKind == JsonValueKind.String)
                content.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType.GetString()!);

            using var response = await client.PostAsync("/api/items", content, Ct);

            Assert.True(c.GetProperty("status").GetInt32() == (int)response.StatusCode,
                $"{name}: expected {c.GetProperty("status").GetInt32()}, got {(int)response.StatusCode}");

            Assert.True(response.Content.Headers.ContentType?.MediaType == "application/problem+json",
                $"{name}: expected a problem, got {response.Content.Headers.ContentType}");

            var problem = await response.ReadJson();
            Assert.Equal(c.GetProperty("status").GetInt32(), problem.GetProperty("status").GetInt32());

            if (c.TryGetProperty("errors", out var keys))
                Assert.Equal(keys.EnumerateArray().Select(k => k.GetString()).Order(),
                    problem.GetProperty("errors").EnumerateObject().Select(p => p.Name).Order());
        }

        // Nothing was stored
        var page = await (await client.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(0, page.GetProperty("items").GetArrayLength());
    }

    [Fact]
    public async Task A_validation_problem_matches_the_fixture()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        using var response = await client.PostAsync("/api/items", Json("""{"kind":"link","url":"not a url"}"""), Ct);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        Fixtures.AssertMatches("problems/validation.json", await response.ReadJson());
    }

    [Fact]
    public async Task A_body_over_1_MB_gets_413_and_one_at_the_limit_does_not()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        // Exactly 1 MB of JSON, padded with an unknown property: it is read, and refused only for its text
        var atLimit = PadTo("""{"kind":"note","text":"ok","pad":""}""", 1024 * 1024);
        using (var response = await client.PostAsync("/api/items", Json(atLimit), Ct))
            Assert.Equal(HttpStatusCode.Created, response.StatusCode);

        var overLimit = PadTo("""{"kind":"note","text":"ok","pad":""}""", 1024 * 1024 + 1);

        using (var response = await client.PostAsync("/api/items", Json(overLimit), Ct))
        {
            Assert.Equal(HttpStatusCode.RequestEntityTooLarge, response.StatusCode);
            Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        }

        // Without a Content-Length, the limit holds as the body is read
        var chunked = new StreamContent(new MemoryStream(Encoding.UTF8.GetBytes(overLimit)));
        chunked.Headers.ContentType = new("application/json");
        using var request = new HttpRequestMessage(HttpMethod.Post, "/api/items") { Content = chunked };
        request.Headers.TransferEncodingChunked = true;

        using (var response = await client.SendAsync(request, Ct))
            Assert.Equal(HttpStatusCode.RequestEntityTooLarge, response.StatusCode);
    }

    [Fact]
    public async Task A_body_with_malformed_chunked_framing_gets_400_not_500()
    {
        // HttpClient can't send broken framing, so write the request to the socket by hand
        var address = fixture.Api.CreateClient().BaseAddress!;
        using var tcp = new System.Net.Sockets.TcpClient();
        await tcp.ConnectAsync(address.Host, address.Port, Ct);
        await using var stream = tcp.GetStream();

        var request = "POST /api/items HTTP/1.1\r\n" +
                      $"Host: {address.Authority}\r\n" +
                      $"Authorization: Dev {Users.New()}\r\n" +
                      "Content-Type: application/json\r\n" +
                      "Transfer-Encoding: chunked\r\n" +
                      "Connection: close\r\n\r\n" +
                      "zz\r\n{}\r\n0\r\n\r\n";

        await stream.WriteAsync(Encoding.ASCII.GetBytes(request), Ct);

        using var reader = new StreamReader(stream, Encoding.ASCII);
        var statusLine = await reader.ReadLineAsync(Ct);

        Assert.Equal("HTTP/1.1 400 Bad Request", statusLine);
    }

    [Fact]
    public async Task A_charset_other_than_UTF_8_gets_415()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var content = new StringContent("""{"kind":"note","text":"x"}""", Encoding.UTF8);
        content.Headers.ContentType = MediaTypeHeaderValue.Parse("application/json; charset=utf-16");

        using var response = await client.PostAsync("/api/items", content, Ct);

        Assert.Equal(HttpStatusCode.UnsupportedMediaType, response.StatusCode);

        using var upperCase = new StringContent("""{"kind":"note","text":"x"}""", Encoding.UTF8);
        upperCase.Headers.ContentType = MediaTypeHeaderValue.Parse("application/json; charset=UTF-8");

        using var accepted = await client.PostAsync("/api/items", upperCase, Ct);
        Assert.Equal(HttpStatusCode.Created, accepted.StatusCode);

        using var quoted = new ByteArrayContent("""{"kind":"note","text":"x"}"""u8.ToArray());
        quoted.Headers.TryAddWithoutValidation("Content-Type", "application/json; charset=\"utf-8\"");

        using var acceptedQuoted = await client.PostAsync("/api/items", quoted, Ct);
        Assert.Equal(HttpStatusCode.Created, acceptedQuoted.StatusCode);
    }

    [Fact]
    public async Task The_feed_is_served_by_an_index_on_user_and_id()
    {
        await using var connection = new Npgsql.NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);

        await using var command = new Npgsql.NpgsqlCommand(
            "select indexdef from pg_indexes where schemaname = 'passel' and tablename = 'mt_doc_item'", connection);

        var definitions = new List<string>();

        await using (var reader = await command.ExecuteReaderAsync(Ct))
            while (await reader.ReadAsync(Ct))
                definitions.Add(reader.GetString(0));

        Assert.True(definitions.Any(d => d.Contains("(user_id, id)", StringComparison.Ordinal)), string.Join("\n", definitions));
    }

    [Fact]
    public async Task The_feed_lists_items_newest_first_and_matches_the_fixture()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        var empty = await (await client.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(0, empty.GetProperty("items").GetArrayLength());
        Assert.Equal(JsonValueKind.Null, empty.GetProperty("nextCursor").ValueKind);

        await Send(client, new { kind = "link", url = "https://example.com/article?id=42" });
        await Send(client, new { kind = "note", text = "Pick up milk" });

        using var response = await client.GetAsync("/api/items", Ct);
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Fixtures.AssertMatches("item-page.json", await response.ReadJson());
    }

    [Fact]
    public async Task Paging_walks_every_item_once_newest_first()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var sent = new List<string>();

        for (var i = 0; i < 7; i++)
            sent.Add((await Send(client, new { kind = "note", text = $"note {i}" })).GetProperty("id").GetString()!);

        sent.Reverse();
        var seen = new List<string>();
        string? cursor = null;
        var pages = 0;

        do
        {
            var page = await (await client.GetAsync(
                cursor is null ? "/api/items?limit=3" : $"/api/items?limit=3&cursor={cursor}", Ct)).ReadJson();

            pages++;
            seen.AddRange(page.GetProperty("items").EnumerateArray().Select(e => e.GetProperty("id").GetString()!));
            cursor = page.GetProperty("nextCursor").GetString();

            if (cursor is not null)
                Assert.Matches(Fixtures.CursorPattern(), cursor);
        } while (cursor is not null);

        Assert.Equal(sent, seen);
        Assert.Equal(3, pages);
    }

    [Fact]
    public async Task A_full_last_page_still_ends_with_a_null_cursor_after_one_more_request()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        for (var i = 0; i < 4; i++)
            await Send(client, new { kind = "note", text = $"note {i}" });

        var first = await (await client.GetAsync("/api/items?limit=2", Ct)).ReadJson();
        var second = await (await client.GetAsync(
            $"/api/items?limit=2&cursor={first.GetProperty("nextCursor").GetString()}", Ct)).ReadJson();

        Assert.Equal(2, second.GetProperty("items").GetArrayLength());
        Assert.Equal(JsonValueKind.Null, second.GetProperty("nextCursor").ValueKind);

        var exact = await (await client.GetAsync("/api/items?limit=4", Ct)).ReadJson();
        Assert.Equal(JsonValueKind.Null, exact.GetProperty("nextCursor").ValueKind);
    }

    [Fact]
    public async Task A_cursor_stays_valid_when_its_item_is_deleted_and_new_items_never_shift_pages()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var ids = new List<string>();

        for (var i = 0; i < 5; i++)
            ids.Add((await Send(client, new { kind = "note", text = $"note {i}" })).GetProperty("id").GetString()!);

        var first = await (await client.GetAsync("/api/items?limit=2", Ct)).ReadJson();
        var cursor = first.GetProperty("nextCursor").GetString();

        // The page ended at ids[3]: delete it, and send a new item
        Assert.Equal(ids[3], first.GetProperty("items")[1].GetProperty("id").GetString());
        Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{ids[3]}", Ct)).StatusCode);
        await Send(client, new { kind = "note", text = "newer" });

        var second = await (await client.GetAsync($"/api/items?limit=2&cursor={cursor}", Ct)).ReadJson();

        Assert.Equal([ids[2], ids[1]],
            second.GetProperty("items").EnumerateArray().Select(e => e.GetProperty("id").GetString()));
    }

    [Theory]
    [InlineData("limit=", "limit")]
    [InlineData("limit=0", "limit")]
    [InlineData("limit=101", "limit")]
    [InlineData("limit=-1", "limit")]
    [InlineData("limit=abc", "limit")]
    [InlineData("limit=1.5", "limit")]
    [InlineData("limit=1&limit=2", "limit")]
    [InlineData("cursor=", "cursor")]
    [InlineData("cursor=nope", "cursor")]
    [InlineData("cursor=AAAAAAAAAAAAAAAAAAAAAA%3D%3D", "cursor")]
    [InlineData("cursor=%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21%21", "cursor")]
    public async Task A_bad_limit_or_cursor_gets_400_keyed_by_the_parameter(string query, string key)
    {
        using var client = fixture.Api.CreateClient(Users.New());

        using var response = await client.GetAsync($"/api/items?{query}", Ct);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);

        var problem = await response.ReadJson();
        Assert.Equal([key], problem.GetProperty("errors").EnumerateObject().Select(p => p.Name));
    }

    [Theory]
    [InlineData("limit=1")]
    [InlineData("limit=100")]
    public async Task A_good_limit_is_accepted(string query)
    {
        using var client = fixture.Api.CreateClient(Users.New());

        using var response = await client.GetAsync($"/api/items?{query}", Ct);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
    }

    [Fact]
    public async Task The_default_page_is_50_items()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        for (var i = 0; i < 51; i++)
            await Send(client, new { kind = "note", text = $"note {i}" });

        var page = await (await client.GetAsync("/api/items", Ct)).ReadJson();

        Assert.Equal(50, page.GetProperty("items").GetArrayLength());
        Assert.Equal(JsonValueKind.String, page.GetProperty("nextCursor").ValueKind);
    }

    [Fact]
    public async Task Delete_answers_204_then_the_item_is_gone_and_a_second_delete_gets_404()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var id = (await Send(client, new { kind = "note", text = "Delete me" })).GetProperty("id").GetString();

        using (var deleted = await client.DeleteAsync($"/api/items/{id}", Ct))
        {
            Assert.Equal(HttpStatusCode.NoContent, deleted.StatusCode);
            Assert.Empty(await deleted.Content.ReadAsByteArrayAsync(Ct));
        }

        await AssertNotFound(client.GetAsync($"/api/items/{id}", Ct));
        await AssertNotFound(client.DeleteAsync($"/api/items/{id}", Ct));

        var page = await (await client.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(0, page.GetProperty("items").GetArrayLength());
    }

    [Fact]
    public async Task Another_users_item_is_404_and_stays_out_of_their_feed()
    {
        using var owner = fixture.Api.CreateClient(Users.New());
        using var other = fixture.Api.CreateClient(Users.New());
        var id = (await Send(owner, new { kind = "note", text = "Mine" })).GetProperty("id").GetString();

        await AssertNotFound(other.GetAsync($"/api/items/{id}", Ct));
        await AssertNotFound(other.DeleteAsync($"/api/items/{id}", Ct));

        var otherPage = await (await other.GetAsync("/api/items", Ct)).ReadJson();
        Assert.Equal(0, otherPage.GetProperty("items").GetArrayLength());

        // Still there for its owner
        Assert.Equal(HttpStatusCode.OK, (await owner.GetAsync($"/api/items/{id}", Ct)).StatusCode);
    }

    [Theory]
    [InlineData("x7Kp2mQ9vR4tL8wN3bZ6cHf")]
    [InlineData("0")]
    [InlineData("not-an-id")]
    [InlineData("123456789012345678901234567890123")]
    [InlineData("%C3%A9")]
    public async Task A_malformed_or_missing_id_is_404(string id)
    {
        using var client = fixture.Api.CreateClient(Users.New());

        await AssertNotFound(client.GetAsync($"/api/items/{id}", Ct));
        await AssertNotFound(client.DeleteAsync($"/api/items/{id}", Ct));
    }

    [Fact]
    public async Task A_user_id_is_not_an_item_id()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var me = await (await client.GetAsync("/api/me", Ct)).ReadJson();

        await AssertNotFound(client.GetAsync($"/api/items/{me.GetProperty("id").GetString()}", Ct));
    }

    [Fact]
    public async Task Timestamps_have_milliseconds_even_when_they_are_zero()
    {
        // The converter is what writes them, so check it directly: a send rarely lands on .000
        var options = new JsonSerializerOptions();
        options.Converters.Add(new Json.TimestampConverter());

        Assert.Equal("\"2026-12-17T10:15:30.000Z\"",
            JsonSerializer.Serialize(new DateTimeOffset(2026, 12, 17, 11, 15, 30, TimeSpan.FromHours(1)), options));

        using var client = fixture.Api.CreateClient(Users.New());
        var sent = await Send(client, new { kind = "note", text = "When?" });
        Assert.Matches(Fixtures.TimestampPattern(), sent.GetProperty("createdAt").GetString()!);
    }

    [Fact]
    public async Task Every_endpoint_needs_credentials()
    {
        using var client = fixture.Api.CreateClient(null);

        foreach (var (method, path) in new[]
                 {
                     (HttpMethod.Get, "/api/me"),
                     (HttpMethod.Get, "/api/items"),
                     (HttpMethod.Post, "/api/items"),
                     (HttpMethod.Get, "/api/items/x7Kp2mQ9vR4tL8wN3bZ6cHf"),
                     (HttpMethod.Delete, "/api/items/x7Kp2mQ9vR4tL8wN3bZ6cHf"),
                     (HttpMethod.Get, "/api/events"),
                 })
        {
            using var request = new HttpRequestMessage(method, path);

            if (method == HttpMethod.Post)
                request.Content = Json("""{"kind":"note","text":"x"}""");

            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, Ct);
            Assert.True(response.StatusCode == HttpStatusCode.Unauthorized, $"{method} {path}: {response.StatusCode}");
        }
    }

    private static async Task<JsonElement> Send(HttpClient client, object body)
    {
        using var response = await client.PostAsync("/api/items", Json(JsonSerializer.Serialize(body)), Ct);

        Assert.True(response.StatusCode == HttpStatusCode.Created,
            $"Expected 201, got {(int)response.StatusCode}: {await response.Content.ReadAsStringAsync(Ct)}");

        return await response.ReadJson();
    }

    private static async Task AssertRejected(HttpClient client, object body, string key)
    {
        using var response = await client.PostAsync("/api/items", Json(JsonSerializer.Serialize(body)), Ct);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal([key], (await response.ReadJson()).GetProperty("errors").EnumerateObject().Select(p => p.Name));
    }

    private static async Task AssertNotFound(Task<HttpResponseMessage> request)
    {
        using var response = await request;

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        Fixtures.AssertMatches("problems/not-found.json", await response.ReadJson());
    }

    private static StringContent Json(string json) => new(json, Encoding.UTF8, "application/json");

    /// <summary>Pads the empty <c>pad</c> property so the UTF-8 body is exactly <paramref name="bytes" /> long.</summary>
    private static string PadTo(string json, int bytes)
    {
        var padding = bytes - Encoding.UTF8.GetByteCount(json);

        return json.Replace("\"pad\":\"\"", $"\"pad\":\"{new string('x', padding)}\"");
    }
}
