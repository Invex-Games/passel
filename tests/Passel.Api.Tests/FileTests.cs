using System.IO.Pipelines;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Files;
using Passel.Api.Ids;
using Passel.Api.Tests.Infrastructure;
using Passel.Api.Users;

namespace Passel.Api.Tests;

/// <summary>
///     Files (decision 0019): uploading, sending, downloading and deleting them, what keeps one user's from another, and
///     both limits. The sweep has tests of its own (<see cref="FileSweeperTests" />).
/// </summary>
public sealed class FileTests(ApiFixture fixture)
{
    private const int MB = 1024 * 1024;

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task An_upload_and_a_send_make_an_item_that_downloads_as_the_same_bytes()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var bytes = Pdf(200_000);

        using var uploaded = await Upload(client, bytes);
        Assert.Equal(HttpStatusCode.Created, uploaded.StatusCode);
        var upload = await uploaded.ReadJson();
        Fixtures.AssertMatches("uploads/upload.json", upload, "size");
        Assert.Equal(bytes.Length, upload.GetProperty("size").GetInt64());

        // The upload isn't an item yet
        Assert.Empty(await Feed(client));

        var body = Fixtures.Text("send/file.json").Replace("Tz6mW3xE9pL5kN8uA2vC7jSr", Id(upload));
        using var sent = await client.PostAsync("/api/items", Json(body), Ct);
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
        var item = await sent.ReadJson();
        Fixtures.AssertMatches("items/file.json", item, "size");
        Assert.Equal(bytes.Length, item.GetProperty("size").GetInt64());
        Assert.Equal($"/api/items/{Id(item)}", sent.Headers.Location?.OriginalString);

        // The feed, the item on its own and the export all show it as the send answered it
        AssertSame(item, Assert.Single(await Feed(client)));
        AssertSame(item, await (await client.GetAsync($"/api/items/{Id(item)}", Ct)).ReadJson());
        var export = await (await client.GetAsync("/api/me/export", Ct)).ReadJson();
        AssertSame(item, Assert.Single(export.GetProperty("items").EnumerateArray()));

        using var download = await client.GetAsync($"/api/items/{Id(item)}/file", Ct);
        Assert.Equal(HttpStatusCode.OK, download.StatusCode);
        Assert.Equal(bytes, await download.Content.ReadAsByteArrayAsync(Ct));
        Assert.Equal(bytes.Length, download.Content.Headers.ContentLength);
    }

    [Fact]
    public async Task A_download_is_an_attachment_that_no_browser_runs_or_keeps()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var item = await SendFile(client, "<script>alert(1)</script>"u8.ToArray(), "page.html");

        using var download = await client.GetAsync($"/api/items/{Id(item)}/file", Ct);

        // What the client says a file is counts for nothing: this one is text
        Assert.Equal("text/plain", item.GetProperty("mediaType").GetString());
        Assert.Equal("text/plain", download.Content.Headers.ContentType?.ToString());
        Assert.Equal("sandbox", Assert.Single(download.Headers.GetValues("Content-Security-Policy")));
        Assert.Equal("nosniff", Assert.Single(download.Headers.GetValues("X-Content-Type-Options")));
        Assert.True(download.Headers.CacheControl?.NoStore);
        Assert.Equal("attachment", download.Content.Headers.ContentDisposition?.DispositionType);
        Assert.Equal("bytes", Assert.Single(download.Headers.AcceptRanges));
        Assert.Equal($"\"{Id(item)}\"", download.Headers.ETag?.ToString());
    }

    [Theory]
    [InlineData("menu.pdf")]
    [InlineData("Café menu – final (2).pdf")]
    [InlineData("写真 🎉.jpg")]
    [InlineData("a \"quoted\" name; filename=evil.exe")]
    [InlineData("100% *'()&=+,@.txt")]
    [InlineData("%2e%2e%2fetc%2fpasswd")]
    [InlineData("=?utf-8?B?ZXZpbA==?=")]
    [InlineData("..hidden..")]
    [InlineData(".gitignore")]
    [InlineData("CON")]
    [InlineData("C:evil.txt")]
    [InlineData(" spaces around ")]
    [InlineData("no extension")]
    public async Task Any_name_comes_back_exactly_and_is_encoded_safely_in_a_download(string name)
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var item = await SendFile(client, [1, 2, 3], name);
        Assert.Equal(name, item.GetProperty("name").GetString());

        using var download = await client.GetAsync($"/api/items/{Id(item)}/file", Ct);
        Assert.Equal(HttpStatusCode.OK, download.StatusCode);

        // As sent: ASCII only, one attachment, and no more parameters than its two names
        var raw = Assert.Single(download.Content.Headers.NonValidated["Content-Disposition"]);
        Assert.All(raw, c => Assert.InRange(c, ' ', '~'));
        var disposition = ContentDispositionHeaderValue.Parse(raw);
        Assert.Equal("attachment", disposition.DispositionType);
        Assert.Equal(["filename", "filename*"], disposition.Parameters.Select(p => p.Name).Order());
        Assert.Equal(name, disposition.FileNameStar);
    }

    [Theory]
    [InlineData("")]
    [InlineData("  ")]
    [InlineData(".")]
    [InlineData("..")]
    [InlineData("../passwd")]
    [InlineData("a/b")]
    [InlineData("a\\b")]
    [InlineData("two\r\nSet-Cookie: lines")]
    [InlineData("nul\0")]
    [InlineData("next\u0085line")]
    [InlineData(null)]
    public async Task A_name_that_is_a_path_or_has_control_characters_is_refused_and_the_upload_can_still_be_sent(string? name)
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var upload = await (await Upload(client, [1])).ReadJson();

        await AssertInvalid(await Send(client, Id(upload), name), "name");
        Assert.Empty(await Feed(client));

        using var sent = await Send(client, Id(upload), "a name");
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
    }

    [Fact]
    public async Task The_longest_name_is_accepted_and_one_more_character_is_not()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var upload = await (await Upload(client, [1])).ReadJson();

        await AssertInvalid(await Send(client, Id(upload), new('a', 256)), "name");

        using var sent = await Send(client, Id(upload), new('é', 255));
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);
    }

    [Fact]
    public async Task An_empty_file_can_be_sent_and_downloaded()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var item = await SendFile(client, [], "empty.txt");
        Assert.Equal(0, item.GetProperty("size").GetInt64());

        using var download = await client.GetAsync($"/api/items/{Id(item)}/file", Ct);
        Assert.Equal(HttpStatusCode.OK, download.StatusCode);
        Assert.Empty(await download.Content.ReadAsByteArrayAsync(Ct));
    }

    [Fact]
    public async Task Ranges_give_the_parts_asked_for()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var bytes = RandomNumberGenerator.GetBytes(300_000);
        var path = $"/api/items/{Id(await SendFile(client, bytes, "data.bin"))}/file";

        // The start, the rest from a point, as a broken download goes on, and the end
        foreach (var (from, to, start, length) in new (long?, long?, int, int)[]
                 {
                     (0, 0, 0, 1), (100_000, null, 100_000, 200_000), (null, 5, 299_995, 5), (299_999, 400_000, 299_999, 1),
                 })
        {
            using var part = await Get(client, path, r => r.Headers.Range = new(from, to));
            Assert.Equal(HttpStatusCode.PartialContent, part.StatusCode);
            Assert.Equal($"bytes {start}-{start + length - 1}/300000", part.Content.Headers.ContentRange?.ToString());
            Assert.Equal(bytes[start..(start + length)], await part.Content.ReadAsByteArrayAsync(Ct));

            // A part is as closed to a browser as the whole
            Assert.Equal("sandbox", Assert.Single(part.Headers.GetValues("Content-Security-Policy")));
            Assert.Equal("attachment", part.Content.Headers.ContentDisposition?.DispositionType);
        }

        using (var past = await Get(client, path, r => r.Headers.Range = new(300_000, null)))
        {
            Assert.Equal(HttpStatusCode.RequestedRangeNotSatisfiable, past.StatusCode);
            Assert.Equal("bytes */300000", past.Content.Headers.ContentRange?.ToString());
        }

        // Several at once get the whole file
        using (var several = await Get(client, path, r => r.Headers.TryAddWithoutValidation("Range", "bytes=0-9,20-29")))
        {
            Assert.Equal(HttpStatusCode.OK, several.StatusCode);
            Assert.Equal(bytes, await several.Content.ReadAsByteArrayAsync(Ct));
        }

        // If-Range: the rest of the same file, but the whole of what isn't
        using var whole = await client.GetAsync(path, Ct);
        var tag = whole.Headers.ETag!;

        using (var same = await Get(client, path, r => (r.Headers.Range, r.Headers.IfRange) = (new(10, null), new(tag))))
            Assert.Equal(HttpStatusCode.PartialContent, same.StatusCode);

        using (var nothingNew = await Get(client, path, r => r.Headers.IfNoneMatch.Add(tag)))
            Assert.Equal(HttpStatusCode.NotModified, nothingNew.StatusCode);

        using (var other = await Get(client, path,
                   r => (r.Headers.Range, r.Headers.IfRange) = (new(10, null), new(new EntityTagHeaderValue("\"other\"")))))
        {
            Assert.Equal(HttpStatusCode.OK, other.StatusCode);
            Assert.Equal(bytes, await other.Content.ReadAsByteArrayAsync(Ct));
        }
    }

    [Fact]
    public async Task Another_users_file_and_upload_answer_as_ones_that_do_not_exist()
    {
        using var owner = fixture.Api.CreateClient(Users.New());
        using var other = fixture.Api.CreateClient(Users.New());
        var item = await SendFile(owner, [1, 2, 3], "mine.bin");
        var waiting = await (await Upload(owner, [4])).ReadJson();
        var unknown = fixture.Api.Services.GetRequiredService<PublicIds>().Encode(Guid.CreateVersion7());

        await AssertSameAnswer(
            await other.GetAsync($"/api/items/{Id(item)}/file", Ct), await other.GetAsync($"/api/items/{unknown}/file", Ct),
            HttpStatusCode.NotFound);

        await AssertSameAnswer(await Send(other, Id(waiting), "x"), await Send(other, unknown, "x"),
            HttpStatusCode.BadRequest);

        await AssertSameAnswer(await other.DeleteAsync($"/api/items/{Id(item)}", Ct),
            await other.DeleteAsync($"/api/items/{unknown}", Ct), HttpStatusCode.NotFound);

        // The owner's are untouched
        using var download = await owner.GetAsync($"/api/items/{Id(item)}/file", Ct);
        Assert.Equal(HttpStatusCode.OK, download.StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await Send(owner, Id(waiting), "x")).StatusCode);
    }

    [Fact]
    public async Task A_note_and_an_upload_that_is_not_sent_have_no_file_to_download()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var note = await (await client.PostAsJsonAsync("/api/items", new { kind = "note", text = "x" }, Ct)).ReadJson();
        var upload = await (await Upload(client, [1])).ReadJson();

        foreach (var id in new[] { Id(note), Id(upload), "not-an-id!" })
        {
            using var response = await client.GetAsync($"/api/items/{id}/file", Ct);
            Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
            Fixtures.AssertMatches("problems/not-found.json", await response.ReadJson());
        }
    }

    [Fact]
    public async Task Uploading_and_downloading_need_a_signed_in_user()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var anonymous = fixture.Api.CreateClient(null);
        var item = await SendFile(client, [1], "x");

        Assert.Equal(HttpStatusCode.Unauthorized, (await Upload(anonymous, [1])).StatusCode);

        // Nor does a token in the URL do: there are no links to a file
        foreach (var query in new[] { "", "?access_token=Dev%20someone" })
            Assert.Equal(HttpStatusCode.Unauthorized,
                (await anonymous.GetAsync($"/api/items/{Id(item)}/file{query}", Ct)).StatusCode);
    }

    [Fact]
    public async Task An_upload_is_sent_once_even_by_sends_that_race()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        for (var round = 1; round <= 5; round++)
        {
            var upload = Id(await (await Upload(client, [1])).ReadJson());
            var sends = await Task.WhenAll(Enumerable.Range(0, 6).Select(i => Send(client, upload, $"name {i}")));

            Assert.Single(sends, r => r.StatusCode == HttpStatusCode.Created);

            foreach (var refused in sends.Where(r => r.StatusCode != HttpStatusCode.Created))
                await AssertInvalid(refused, "uploadId");

            Assert.Equal(round, (await Feed(client)).Count);
        }
    }

    [Theory]
    [InlineData("")]
    [InlineData("not-an-id!")]
    [InlineData(null)]
    public async Task A_send_without_an_upload_is_refused(string? uploadId)
    {
        using var client = fixture.Api.CreateClient(Users.New());

        await AssertInvalid(await Send(client, uploadId, "x"), "uploadId");
        Assert.Empty(await Feed(client));
    }

    [Fact]
    public async Task Streams_and_pushes_tell_of_a_file_and_the_push_says_only_its_kind()
    {
        await using var fcm = await FakeFcm.Start();
        await using var api = Start(fixture.ConnectionString, fcm.Settings);
        var subject = FakeGoogle.NewSubject();
        using var sender = await SignedIn.As(api, subject);
        using var phone = await SignedIn.As(api, subject);

        Assert.Equal(HttpStatusCode.NoContent,
            (await phone.Client.PutAsJsonAsync("/api/devices/current/push", new { token = DeviceTests.PushToken() }, Ct))
            .StatusCode);

        await using var events = await EventStream.Open(phone.Client, Ct);
        await events.Next();

        var item = await SendFile(sender.Client, Pdf(1000), "salary 2026.pdf");

        var created = await events.Next();
        Assert.Equal("item-created", created.Name);
        AssertSame(item, JsonDocument.Parse(created.Data).RootElement);

        var message = Assert.Single(await fcm.WaitFor(1));
        Assert.Equal("file", message.Data["kind"]);
        Assert.Equal(Id(item), message.Data["itemId"]);
        Assert.DoesNotContain("salary", message.Body);
        Assert.DoesNotContain("pdf", message.Body);

        Assert.Equal(HttpStatusCode.NoContent, (await sender.Client.DeleteAsync($"/api/items/{Id(item)}", Ct)).StatusCode);
        Assert.Equal("item-deleted", (await events.Next()).Name);
    }

    [Fact]
    public async Task Deleting_the_item_deletes_the_bytes_and_frees_their_room()
    {
        await using var api = Start(fixture.ConnectionString, new() { ["Files:MaxUserBytes"] = $"{MB}" });
        using var client = api.CreateClient(Users.New());
        var item = await SendFile(client, new byte[MB], "all of it");
        Assert.Single(Kept(api));
        Assert.Equal(HttpStatusCode.Conflict, (await Upload(client, [1])).StatusCode);

        Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{Id(item)}", Ct)).StatusCode);

        Assert.Empty(Kept(api));
        Assert.Equal(HttpStatusCode.NotFound, (await client.GetAsync($"/api/items/{Id(item)}/file", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await Upload(client, new byte[MB])).StatusCode);
    }

    [Fact]
    public async Task Deleting_the_account_deletes_every_file_of_it_sent_or_not_and_no_one_elses()
    {
        await using var api = Start(fixture.ConnectionString, []);
        using var leaver = api.CreateClient(Users.New());
        using var stayer = api.CreateClient(Users.New());
        await SendFile(leaver, [1], "sent");
        await Upload(leaver, [2]);
        var kept = await SendFile(stayer, [3], "kept");
        Assert.Equal(3, Kept(api).Length);

        await DeleteAccount(leaver);

        Assert.Single(Kept(api));
        Assert.Equal([3], await stayer.GetByteArrayAsync($"/api/items/{Id(kept)}/file", Ct));
    }

    [Fact]
    public async Task An_upload_that_ends_after_its_account_was_deleted_leaves_nothing()
    {
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, [], logs);
        var user = Users.New();
        using var client = api.CreateClient(user);
        await client.GetAsync("/api/me", Ct);

        await using var upload = await RawUpload.Start(api, user, 2000);
        await upload.Send(new byte[1000]);
        await Eventually(() => Temps(api).Length == 1);
        await DeleteAccount(client);
        await upload.Send(new byte[1000]);

        Assert.Equal(401, (await upload.Response()).Status);
        Assert.Empty(Kept(api));
        Assert.Empty(Temps(api));
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task Uploads_and_sends_that_race_the_accounts_deletion_leave_nothing_and_never_fail()
    {
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, [], logs);

        for (var round = 0; round < 8; round++)
        {
            using var client = api.CreateClient(Users.New());
            var me = await (await client.GetAsync("/api/me", Ct)).ReadJson();
            var uploads = await Task.WhenAll(Enumerable.Range(0, 4).Select(async _ => Id(await (await Upload(client, [1])).ReadJson())));

            var racing = uploads.Select(id => Send(client, id, "x"))
                .Concat(Enumerable.Range(0, 4).Select(_ => Upload(client, [2])))
                .ToList();

            racing.Add(DeleteAccount(client, Id(me)));
            var answers = await Task.WhenAll(racing);

            Assert.All(answers, a => Assert.True((int)a.StatusCode < 500, $"{a.StatusCode}"));
        }

        // The development scheme makes a deleted user again when it next calls, so some may own files anew: what matters
        // is that every file kept has a row, and that every row has its file
        var ids = Kept(api).Select(f => Guid.ParseExact(Path.GetFileName(f), "N")).ToArray();
        Assert.Equal(ids.Length, (await api.Services.GetRequiredService<StoredFiles>().Existing(ids, Ct)).Count);
        Assert.Empty(Temps(api));
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_file_over_the_limit_is_refused_part_way_through_the_stream(bool lengthDeclared)
    {
        await using var api = Start(fixture.ConnectionString, new() { ["Files:MaxFileBytes"] = $"{MB}" });
        var user = Users.New();
        using var client = api.CreateClient(user);

        // At the limit is fine, and the framing of a body with no length isn't counted
        Assert.Equal(HttpStatusCode.Created, (await Upload(client, new byte[MB], chunked: !lengthDeclared)).StatusCode);

        // The answer comes before the body has ended: with a length before any of it, without one at the first byte over
        await using var upload = await RawUpload.Start(api, user, lengthDeclared ? MB + 1 : null);

        if (!lengthDeclared)
        {
            await upload.Send(new byte[MB]);
            await Eventually(() => Temps(api).Any(t => new FileInfo(t).Length > 0));
            await upload.Send(new byte[1]);
        }

        var (status, rest) = await upload.Response();
        Assert.Equal(413, status);
        AssertProblem("problems/file-too-large.json", rest);
        await Eventually(() => Temps(api).Length == 0);
        Assert.Single(Kept(api));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_full_quota_is_refused_part_way_through_the_stream_and_counts_uploads_never_sent(bool lengthDeclared)
    {
        await using var api = Start(fixture.ConnectionString,
            new() { ["Files:MaxFileBytes"] = $"{2 * MB}", ["Files:MaxUserBytes"] = $"{3 * MB}" });

        var user = Users.New();
        using var client = api.CreateClient(user);
        await SendFile(client, new byte[MB], "sent");
        Assert.Equal(HttpStatusCode.Created, (await Upload(client, new byte[MB])).StatusCode);

        // 1 MB is left, and this file is within the limit of one
        await using var upload = await RawUpload.Start(api, user, lengthDeclared ? MB + 1 : null);

        if (!lengthDeclared)
        {
            await upload.Send(new byte[MB]);
            await Eventually(() => Temps(api).Any(t => new FileInfo(t).Length > 0));
            await upload.Send(new byte[1]);
        }

        var (status, rest) = await upload.Response();
        Assert.Equal(409, status);
        AssertProblem("problems/storage-full.json", rest);
        await Eventually(() => Temps(api).Length == 0);

        // Nothing was deleted to make room, another user has all of theirs, and the last of it can still be filled
        Assert.Equal(2, Kept(api).Length);
        using var other = api.CreateClient(Users.New());
        Assert.Equal(HttpStatusCode.Created, (await Upload(other, new byte[2 * MB])).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await Upload(client, new byte[MB])).StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, (await Upload(client, [1])).StatusCode);
        Assert.Equal(0, api.Services.GetRequiredService<UploadsInProgress>().Tracked);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Two_uploads_that_race_for_the_last_of_the_quota_never_both_get_it(bool onTwoInstances)
    {
        // Each instance counts its own uploads in memory, so with two only the database can decide
        var settings = new Dictionary<string, string> { ["Files:MaxUserBytes"] = $"{3 * MB}" };
        await using var api = Start(fixture.ConnectionString, settings);
        await using var second = onTwoInstances ? Start(fixture.ConnectionString, settings) : null;

        for (var round = 0; round < 10; round++)
        {
            var user = Users.New();
            var chunked = round % 2 == 0;
            using var one = api.CreateClient(user);
            using var two = (second ?? api).CreateClient(user);
            await one.GetAsync("/api/me", Ct);

            var answers = await Task.WhenAll(
                Task.Run(() => Upload(one, new byte[2 * MB], chunked), Ct),
                Task.Run(() => Upload(two, new byte[2 * MB], chunked), Ct));

            // With no length declared, each may take part of the room on one instance until neither fits. Otherwise one
            // always gets it
            var created = answers.Count(a => a.StatusCode == HttpStatusCode.Created);
            Assert.True(created == 1 || (created == 0 && !onTwoInstances && chunked), $"{created} of the two were kept");
            Assert.All(answers, a => Assert.True(a.StatusCode is HttpStatusCode.Created or HttpStatusCode.Conflict, $"{a.StatusCode}"));

            var used = await api.Services.GetRequiredService<StoredFiles>().Used(await UserId(api, one), Ct);
            Assert.Equal(created * 2L * MB, used);
        }

        Assert.Empty(Temps(api));
        Assert.Equal(0, api.Services.GetRequiredService<UploadsInProgress>().Tracked);
    }

    [Fact]
    public async Task Uploads_at_once_that_fit_together_are_all_kept()
    {
        await using var api = Start(fixture.ConnectionString, new() { ["Files:MaxUserBytes"] = $"{4 * MB}" });

        for (var round = 0; round < 5; round++)
        {
            using var client = api.CreateClient(Users.New());
            await client.GetAsync("/api/me", Ct);
            var answers = await Task.WhenAll(Enumerable.Range(0, 4).Select(_ => Task.Run(() => Upload(client, new byte[MB]), Ct)));
            Assert.All(answers, a => Assert.Equal(HttpStatusCode.Created, a.StatusCode));
        }
    }

    [Theory]
    [InlineData(true, true)]
    [InlineData(true, false)]
    [InlineData(false, true)]
    [InlineData(false, false)]
    public async Task An_aborted_upload_leaves_nothing_behind_and_is_no_error(bool lengthDeclared, bool reset)
    {
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, [], logs);
        var user = Users.New();
        using var client = api.CreateClient(user);
        var userId = await UserId(api, client);

        await using (var upload = await RawUpload.Start(api, user, lengthDeclared ? 4 * MB : null))
        {
            await upload.Send(new byte[MB]);
            await Eventually(() => Temps(api).Any(t => new FileInfo(t).Length > 0));

            if (reset)
                upload.Abort();
            else
                upload.CloseSending();

            await Eventually(() => Temps(api).Length == 0);
        }

        Assert.Empty(Kept(api));
        Assert.Equal(0, api.Services.GetRequiredService<UploadsInProgress>().Tracked);
        Assert.Equal(0, await api.Services.GetRequiredService<StoredFiles>().Used(userId, Ct));

        // The upload's line in the request log comes last. Someone losing their signal wakes no one
        var requests = await logs.WaitForRequests(2);
        Assert.Equal(2, requests.Count);
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
        Assert.DoesNotContain(requests, r => r.State.Values.Any(v => v is "500"));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task An_upload_that_stops_arriving_is_given_up_and_is_no_error(bool lengthDeclared)
    {
        using var logs = new CapturedLogs();

        await using (var api = Start(fixture.ConnectionString, new() { ["Files:IdleTimeout"] = "00:00:01" }, logs))
        {
            await using var upload = await RawUpload.Start(api, Users.New(), lengthDeclared ? 2000 : null);
            await upload.Send(new byte[1000]);

            Assert.Equal(408, (await upload.Response()).Status);
            await Eventually(() => Temps(api).Length == 0);
            Assert.Empty(Kept(api));
        }

        // Nor from the server itself, once it is done with the rest of the body
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task A_download_that_is_given_up_is_no_error()
    {
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var item = await SendFile(client, new byte[20 * MB], "big");

        using (var download = await client.GetAsync($"/api/items/{Id(item)}/file", HttpCompletionOption.ResponseHeadersRead, Ct))
        await using (var body = await download.Content.ReadAsStreamAsync(Ct))
            await body.ReadExactlyAsync(new byte[1000], Ct);

        Assert.Equal(3, (await logs.WaitForRequests(3)).Count);
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task An_upload_that_would_leave_the_disk_too_full_is_refused_with_a_warning_and_the_rest_still_works()
    {
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, new() { ["Files:MinFreeBytes"] = $"{1L << 60}" }, logs);
        using var client = api.CreateClient(Users.New());

        using var refused = await Upload(client, [1, 2, 3]);

        Assert.Equal(HttpStatusCode.InsufficientStorage, refused.StatusCode);
        Fixtures.AssertMatches("problems/server-storage-full.json", await refused.ReadJson());
        Assert.Contains(logs.All, e => e.Level == LogLevel.Warning && e.Category == typeof(DiskSpace).FullName &&
                                       e.Rendered.Contains("Files:MinFreeBytes"));
        Assert.Empty(Kept(api));
        Assert.Equal(HttpStatusCode.Created,
            (await client.PostAsJsonAsync("/api/items", new { kind = "note", text = "still works" }, Ct)).StatusCode);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task An_upload_of_any_size_leaves_the_disk_its_margin(bool lengthDeclared)
    {
        // A disk with room for 5 MB above its margin
        await using var api = Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        var uploads = OnADiskWith(api, 5 * MB);
        var userId = await UserId(api, client);

        var (_, failure) = await Receive(uploads, userId, 6 * MB, lengthDeclared);
        Assert.Equal(UploadFailure.DiskLow, failure);
        Assert.Empty(Kept(api));
        Assert.Empty(Temps(api));

        // The refused one holds on to nothing
        var (file, _) = await Receive(uploads, userId, 4 * MB, lengthDeclared);
        Assert.Equal(4 * MB, file?.Size);
        Assert.Equal(UploadFailure.DiskLow, (await Receive(uploads, userId, 2 * MB, lengthDeclared)).Failure);
    }

    [Fact]
    public async Task Uploads_at_once_share_what_the_disk_has_left()
    {
        await using var api = Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        using var otherClient = api.CreateClient(Users.New());
        var uploads = OnADiskWith(api, 5 * MB);
        var one = await UserId(api, client);
        var other = await UserId(api, otherClient);

        // The first has room for all of its 4 MB, though none of them has arrived
        var body = new Pipe();
        var first = uploads.Receive(one, body.Reader, 4 * MB, Ct);
        Assert.Equal(UploadFailure.DiskLow, (await Receive(uploads, other, 4 * MB, true)).Failure);
        Assert.Equal(UploadFailure.DiskLow, (await Receive(uploads, other, 4 * MB, false)).Failure);
        Assert.NotNull((await Receive(uploads, other, MB / 2, false)).File);

        await body.Writer.WriteAsync(new byte[4 * MB], Ct);
        await body.Writer.CompleteAsync();
        Assert.Equal(4 * MB, (await first).File?.Size);

        // One that breaks off gives its room back
        api.Services.GetRequiredService<FileStorage>().Delete((await first).File!.Id);
        var broken = new Pipe();
        var second = uploads.Receive(one, broken.Reader, 4 * MB, Ct);
        await broken.Writer.WriteAsync(new byte[MB], Ct);
        await broken.Writer.CompleteAsync(new IOException("The connection was reset"));
        Assert.Equal(UploadFailure.Broken, (await second).Failure);
        Assert.NotNull((await Receive(uploads, other, 4 * MB, true)).File);
    }

    /// <summary>
    ///     This API's uploads, on a disk that has <paramref name="room" /> bytes above its margin before any is written:
    ///     the machine's own free space changes while the tests run.
    /// </summary>
    private static FileUploads OnADiskWith(ApiFactory api, long room)
    {
        const long margin = 1000 * MB;

        var disk = new DiskSpace(
            () => margin + room - Kept(api).Concat(Temps(api)).Sum(f => new FileInfo(f).Length), margin,
            api.Services.GetRequiredService<ILogger<DiskSpace>>());

        return ActivatorUtilities.CreateInstance<FileUploads>(api.Services, disk);
    }

    private static Task<(StoredFile? File, UploadFailure? Failure)> Receive(FileUploads uploads, Guid userId, int size,
        bool lengthDeclared) =>
        uploads.Receive(userId, PipeReader.Create(new MemoryStream(new byte[size])), lengthDeclared ? size : null, Ct);

    [Fact]
    public async Task Uploads_have_a_rate_limit_of_their_own()
    {
        await using var api = Start(fixture.ConnectionString, new() { ["RateLimits:UploadsPerMinute"] = "2" });
        using var client = api.CreateClient(Users.New());
        using var other = api.CreateClient(Users.New());
        var upload = await (await Upload(client, [1])).ReadJson();
        Assert.Equal(HttpStatusCode.Created, (await Upload(client, [1])).StatusCode);

        using var refused = await Upload(client, [1]);
        Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
        Assert.InRange(refused.Headers.RetryAfter!.Delta!.Value.TotalSeconds, 1, 60);
        Assert.Equal("At most 2 uploads a minute. Try again after Retry-After seconds.",
            (await refused.ReadJson()).GetProperty("detail").GetString());

        // Neither sends nor another user's uploads are held up
        Assert.Equal(HttpStatusCode.Created, (await Send(client, Id(upload), "x")).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await Upload(other, [1])).StatusCode);
    }

    /// <summary>The other endpoints' limits have tests of their own.</summary>
    [Fact]
    public async Task An_upload_may_be_larger_than_the_servers_usual_30_MB()
    {
        using var client = fixture.Api.CreateClient(Users.New());

        Assert.Equal(HttpStatusCode.Created, (await Upload(client, new byte[31 * MB])).StatusCode);
    }

    [Fact]
    public async Task Names_and_content_never_reach_the_log()
    {
        const string name = "divorce papers.txt";
        const string content = "the secret content";
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());

        var item = await SendFile(client, Encoding.UTF8.GetBytes(content), name);
        using var download = await client.GetAsync($"/api/items/{Id(item)}/file", Ct);
        using var export = await client.GetAsync("/api/me/export/files", Ct);
        Assert.Equal(HttpStatusCode.OK, export.StatusCode);
        var again = await (await Upload(client, [1])).ReadJson();
        await Send(client, Id(again), $"{name}\n");
        await client.DeleteAsync($"/api/items/{Id(item)}", Ct);
        await DeleteAccount(client);

        Assert.True((await logs.WaitForRequests(8)).Count >= 8);
        Assert.DoesNotContain(logs.All, e => e.Rendered.Contains("divorce", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(logs.All, e => e.Rendered.Contains("secret content", StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public async Task A_file_whose_bytes_are_lost_answers_404_and_logs_an_error()
    {
        using var logs = new CapturedLogs();
        await using var api = Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var item = await SendFile(client, [1], "lost");
        File.Delete(Assert.Single(Kept(api)));

        using var download = await client.GetAsync($"/api/items/{Id(item)}/file", Ct);

        Assert.Equal(HttpStatusCode.NotFound, download.StatusCode);
        Assert.Contains(logs.All, e => e.Level == LogLevel.Error && e.Category == typeof(FileEndpoints).FullName);

        // Its item can still be deleted
        Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{Id(item)}", Ct)).StatusCode);
    }

    /// <summary>Production, on the API's own data-only role, so a missing privilege can't hide behind a superuser.</summary>
    [Fact]
    public async Task Files_work_on_the_APIs_own_role()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        await using var production = new ApiFactory(database.Api, "Production");
        production.StartServer();

        // Production can't reach the fake Google over http, so the token is made as a sign-in would make it
        var services = production.Services;
        var user = await services.GetRequiredService<UserAccounts>()
            .FindOrCreateSignedInUser(new(FakeGoogle.Issuer, FakeGoogle.NewSubject(), "Prod User"), Ct) ??
                   throw new InvalidOperationException("The signup cap refused the user");

        var (sessionId, _) = (await services.GetRequiredService<Installations>().Create(user.Id, Ct))!.Value;
        var publicId = services.GetRequiredService<PublicIds>().Encode(user.Id);
        using var client = production.CreateBearerClient(services.GetRequiredService<AccessTokens>().Issue(publicId, sessionId));

        var first = await SendFile(client, [1], "one");
        await SendFile(client, [2], "two");
        await Upload(client, [3]);
        Assert.Equal([1], await client.GetByteArrayAsync($"/api/items/{Id(first)}/file", Ct));
        Assert.Equal(HttpStatusCode.OK, (await client.GetAsync("/api/me/export/files", Ct)).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{Id(first)}", Ct)).StatusCode);
        await Sweeper(production).Sweep(Ct);
        Assert.Equal(2, Kept(production).Length);

        Assert.Equal(HttpStatusCode.NoContent, (await DeleteAccount(client, publicId)).StatusCode);
        Assert.Empty(Kept(production));
        Assert.Equal(["0"], await database.Query(database.Admin, "select count(*)::text from passel.file"));
    }

    /// <summary>
    ///     The release before files deletes an item or an account without knowing of its files. The foreign keys take the
    ///     rows then, and this release's sweep the bytes, once it is back.
    /// </summary>
    [Fact]
    public async Task What_the_previous_release_deletes_takes_the_files_rows_with_it()
    {
        await using var api = Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        await SendFile(client, [1], "one");
        await SendFile(client, [2], "two");
        await Upload(client, [3]);
        var userId = await UserId(api, client);
        var files = api.Services.GetRequiredService<StoredFiles>();
        var ids = Kept(api).Select(f => Guid.ParseExact(Path.GetFileName(f), "N")).ToArray();
        Assert.Equal(3, (await files.Existing(ids, Ct)).Count);

        await using var connection = new NpgsqlConnection(fixture.ConnectionString);
        await connection.OpenAsync(Ct);

        await SchemaDatabase.Execute(connection,
            $"delete from passel.mt_doc_item where id = (select id from passel.mt_doc_item where user_id = '{userId}' limit 1)");
        Assert.Equal(2, (await files.Existing(ids, Ct)).Count);

        await SchemaDatabase.Execute(connection, $"delete from passel.mt_doc_user where id = '{userId}'");
        Assert.Empty(await files.Existing(ids, Ct));
    }

    internal static ApiFactory Start(string connectionString, Dictionary<string, string> settings, CapturedLogs? logs = null)
    {
        var api = new ApiFactory(connectionString, "Development", logs, settings);
        api.StartServer();

        return api;
    }

    internal static FileSweeper Sweeper(ApiFactory api) =>
        api.Services.GetServices<Microsoft.Extensions.Hosting.IHostedService>().OfType<FileSweeper>().Single();

    /// <summary>The finished files on this API's disk.</summary>
    internal static string[] Kept(ApiFactory api) =>
        Directory.Exists(api.FilesRoot) ? Directory.GetFiles(api.FilesRoot) : [];

    /// <summary>The unfinished uploads on this API's disk.</summary>
    internal static string[] Temps(ApiFactory api) =>
        Directory.Exists(Path.Combine(api.FilesRoot, "tmp")) ? Directory.GetFiles(Path.Combine(api.FilesRoot, "tmp")) : [];

    internal static async Task<HttpResponseMessage> Upload(HttpClient client, byte[] bytes, bool chunked = false)
    {
        using var content = new ByteArrayContent(bytes);

        // A lie, which counts for nothing
        content.Headers.ContentType = new("text/html");

        using var request = new HttpRequestMessage(HttpMethod.Post, "/api/uploads") { Content = content };
        request.Headers.TransferEncodingChunked = chunked;

        return await client.SendAsync(request, Ct);
    }

    internal static Task<HttpResponseMessage> Send(HttpClient client, string? uploadId, string? name) =>
        client.PostAsJsonAsync("/api/items", new { kind = "file", uploadId, name }, Ct);

    /// <summary>Uploads and sends a file, and returns its item.</summary>
    internal static async Task<JsonElement> SendFile(HttpClient client, byte[] bytes, string name)
    {
        using var uploaded = await Upload(client, bytes);
        Assert.Equal(HttpStatusCode.Created, uploaded.StatusCode);
        using var sent = await Send(client, Id(await uploaded.ReadJson()), name);
        Assert.Equal(HttpStatusCode.Created, sent.StatusCode);

        return await sent.ReadJson();
    }

    internal static string Id(JsonElement element) => element.GetProperty("id").GetString()!;

    internal static async Task<Guid> UserId(ApiFactory api, HttpClient client)
    {
        var me = await (await client.GetAsync("/api/me", Ct)).ReadJson();
        Assert.True(api.Services.GetRequiredService<PublicIds>().TryDecode(Id(me), out var id));

        return id;
    }

    internal static async Task Eventually(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow.AddSeconds(15);

        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "It didn't happen within 15 seconds");
            await Task.Delay(20, Ct);
        }
    }

    private static byte[] Pdf(int size)
    {
        var bytes = RandomNumberGenerator.GetBytes(size);
        "%PDF-1.7"u8.CopyTo(bytes);

        return bytes;
    }

    private static async Task<List<JsonElement>> Feed(HttpClient client) =>
        [.. (await (await client.GetAsync("/api/items?limit=100", Ct)).ReadJson()).GetProperty("items").EnumerateArray()];

    private static async Task<HttpResponseMessage> Get(HttpClient client, string path, Action<HttpRequestMessage> with)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, path);
        with(request);

        return await client.SendAsync(request, Ct);
    }

    private static StringContent Json(string json) => new(json, Encoding.UTF8, "application/json");

    private static void AssertSame(JsonElement expected, JsonElement actual) =>
        Assert.True(JsonElement.DeepEquals(expected, actual), $"Expected {expected}, got {actual}");

    private static async Task AssertInvalid(HttpResponseMessage response, string key)
    {
        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal([key], (await response.ReadJson()).GetProperty("errors").EnumerateObject().Select(p => p.Name));
    }

    private static async Task AssertSameAnswer(HttpResponseMessage one, HttpResponseMessage two, HttpStatusCode status)
    {
        Assert.Equal(status, one.StatusCode);
        Assert.Equal(status, two.StatusCode);

        // The same but for each response's own trace id
        Assert.Equal(await Text(one), await Text(two));

        static async Task<string> Text(HttpResponseMessage response) => string.Join(", ",
            (await response.ReadJson()).EnumerateObject().Where(p => p.Name != "traceId").Select(p => p.ToString()));
    }

    private static void AssertProblem(string name, string response)
    {
        Assert.Contains("Content-Type: application/problem+json", response);
        var json = response[response.IndexOf('{')..(response.LastIndexOf('}') + 1)];

        // The detail gives the limit, which these tests lower
        Fixtures.AssertMatches(name, JsonDocument.Parse(json).RootElement, "detail");
    }

    private static async Task<HttpResponseMessage> DeleteAccount(HttpClient client, string? userId = null)
    {
        userId ??= Id(await (await client.GetAsync("/api/me", Ct)).ReadJson());

        using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me") { Content = JsonContent.Create(new { userId }) };

        return await client.SendAsync(request, Ct);
    }
}
