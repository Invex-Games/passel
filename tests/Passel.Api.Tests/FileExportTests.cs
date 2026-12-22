using System.IO.Compression;
using System.Net;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Passel.Api.Files;
using Passel.Api.Ids;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     Exporting files as a zip (decisions 0010 and 0019): what it holds, that it is never taken for whole when it
///     isn't, and what keeps one user from tying up the server with it. The zip's format has tests of its own
///     (<see cref="StoredZipTests" />).
/// </summary>
public sealed class FileExportTests(ApiFixture fixture)
{
    private const int MB = 1024 * 1024;
    private const string Path = "/api/me/export/files";

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task The_zip_holds_the_callers_sent_files_only_and_says_which_item_each_belongs_to()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var other = fixture.Api.CreateClient(Users.New());
        byte[][] contents = [RandomNumberGenerator.GetBytes(300_000), [], "PK\u0007\u0008"u8.ToArray()];
        var ids = new List<string>();

        foreach (var content in contents)
            ids.Add(FileTests.Id(await FileTests.SendFile(client, content, "same name.txt")));

        await client.PostAsJsonAsync("/api/items", new { kind = "note", text = "not a file" }, Ct);
        await FileTests.Upload(client, [4]);
        await FileTests.SendFile(other, [5], "someone else's");

        using var response = await Open(client);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        var bytes = await response.Content.ReadAsByteArrayAsync(Ct);
        Assert.Equal(bytes.Length, response.Content.Headers.ContentLength);

        // Newest first, as the feed and the export of the items have them. The oldest keeps its name
        var files = Unzip(bytes);
        Assert.Equal(["same name (3).txt", "same name (2).txt", "same name.txt"], files.Select(f => f.Name));
        Assert.Equal(Enumerable.Reverse(contents), files.Select(f => f.Bytes));
        Assert.Equal(Enumerable.Reverse(ids), files.Select(f => f.Comment));

        var export = await (await client.GetAsync("/api/me/export", Ct)).ReadJson();
        Assert.Equal(files.Select(f => f.Comment),
            export.GetProperty("items").EnumerateArray().Where(i => i.GetProperty("kind").GetString() == "file")
                .Select(FileTests.Id));
    }

    /// <summary>Which names change, and how, is in <see cref="ExportNamesTests" />.</summary>
    [Fact]
    public async Task Whatever_name_the_API_takes_the_export_works_and_nothing_logs_it()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());

        string[] sent =
        [
            "Café secret menu.pdf", "secret 日本語 😀.txt", "secret: *?\"<>|.txt", "secret\uFFFE.txt", "secret...", "SECRET", "CON", "missing.txt",
            new string('日', 255), new string('x', 251) + ".txt",
        ];

        foreach (var name in sent)
            await FileTests.SendFile(client, [1], name);

        using var response = await Open(client);

        var bytes = await response.Content.ReadAsByteArrayAsync(Ct);
        Assert.Equal(bytes.Length, response.Content.Headers.ContentLength);
        Assert.Equal(
            [
                "Café secret menu.pdf", "secret 日本語 😀.txt", "secret_ ______.txt", "secret_.txt", "secret", "SECRET (2)", "_CON", "missing (2).txt",
                new string('日', 85), new string('x', 146) + ".txt",
            ],
            Unzip(bytes).Select(f => f.Name).Reverse());

        await logs.WaitForRequests(2 * sent.Length + 1);
        Assert.DoesNotContain(logs.All, e => $"{e}".Contains("secret", StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public async Task The_zip_is_an_attachment_that_no_browser_runs_or_keeps()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        await FileTests.SendFile(client, [1], "x");

        using var response = await Open(client);

        Assert.Equal("application/zip", response.Content.Headers.ContentType?.ToString());
        Assert.Equal("sandbox", Assert.Single(response.Headers.GetValues("Content-Security-Policy")));
        Assert.Equal("nosniff", Assert.Single(response.Headers.GetValues("X-Content-Type-Options")));
        Assert.True(response.Headers.CacheControl?.NoStore);
        Assert.Matches("""\Aattachment; filename="passel-files-\d{4}-\d{2}-\d{2}\.zip"\z""",
            Assert.Single(response.Content.Headers.NonValidated["Content-Disposition"]));
    }

    [Fact]
    public async Task A_user_with_no_files_gets_204_and_nobody_gets_anything_without_signing_in()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var anonymous = fixture.Api.CreateClient(null);
        await client.PostAsJsonAsync("/api/items", new { kind = "note", text = "not a file" }, Ct);
        await FileTests.Upload(client, [1]);

        using var response = await Open(client);

        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
        Assert.True(response.Headers.CacheControl?.NoStore);

        foreach (var query in new[] { "", "?access_token=Dev%20someone" })
            Assert.Equal(HttpStatusCode.Unauthorized, (await anonymous.GetAsync(Path + query, Ct)).StatusCode);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_file_deleted_before_the_zip_reaches_it_breaks_the_download(bool wholeAccount)
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var items = await SendLargeFiles(client);

        using var response = await Open(client);
        await using var body = await response.Content.ReadAsStreamAsync(Ct);
        await body.ReadExactlyAsync(new byte[1000], Ct);

        // The oldest comes last, and the server can't be there yet: nobody reads what comes before it
        if (wholeAccount)
            Assert.Equal(HttpStatusCode.NoContent, (await DeleteAccount(client)).StatusCode);
        else
            Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{items[0]}", Ct)).StatusCode);

        await AssertBreaksOff(response, body, 1000);
        await FileTests.Eventually(() => Running(api) == 0);

        // Nobody has to be woken for it
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
        Assert.Contains(logs.All, e => e.Category == typeof(FileExports).FullName && e.Level == LogLevel.Information);

        // Started again, it holds what there is now
        using var again = await Open(client);

        if (wholeAccount)
        {
            Assert.Equal(HttpStatusCode.NoContent, again.StatusCode);
            Assert.Empty(FileTests.Kept(api));
        }
        else
        {
            Assert.Equal([items[2], items[1]], Unzip(await again.Content.ReadAsByteArrayAsync(Ct)).Select(f => f.Comment));
        }
    }

    [Fact]
    public async Task Bytes_that_are_lost_while_the_zip_is_sent_break_the_download_and_log_an_error()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var items = await SendLargeFiles(client);

        using var response = await Open(client);
        await using var body = await response.Content.ReadAsStreamAsync(Ct);
        await body.ReadExactlyAsync(new byte[1000], Ct);
        File.Delete(await OnDisk(api, client, items[0]));

        await AssertBreaksOff(response, body, 1000);
        await FileTests.Eventually(() => Running(api) == 0);
        Assert.Single(logs.All, e => e.Level == LogLevel.Error);
    }

    [Fact]
    public async Task Files_whose_bytes_were_lost_before_are_listed_in_the_zip_and_log_errors()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var gone = FileTests.Id(await FileTests.SendFile(client, [1], "Café: gone?.txt"));
        // Of the list's own name, which it gives up to the list
        var whole = FileTests.Id(await FileTests.SendFile(client, [2], "Missing.txt"));
        var cut = FileTests.Id(await FileTests.SendFile(client, [3, 4], "cut short"));
        File.Delete(await OnDisk(api, client, gone));
        await File.WriteAllBytesAsync(await OnDisk(api, client, cut), [3], Ct);

        using var response = await Open(client);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        var bytes = await response.Content.ReadAsByteArrayAsync(Ct);
        Assert.Equal(bytes.Length, response.Content.Headers.ContentLength);
        var files = Unzip(bytes);
        Assert.Equal([("Missing (2).txt", whole), ("missing.txt", "")], files.Select(f => (f.Name, f.Comment)));
        Assert.Equal([2], files[0].Bytes);
        // Named as they were sent, since they aren't in the zip under any other name
        var lines = System.Text.Encoding.UTF8.GetString(files[1].Bytes).Split("\r\n");
        Assert.Equal([$"{cut} cut short", $"{gone} Café: gone?.txt", ""], lines[^3..]);
        Assert.Equal(2, logs.All.Count(e => e.Level == LogLevel.Error && e.Category == typeof(FileExports).FullName));

        // With nothing but lost ones, the answer isn't that there are no files
        await client.DeleteAsync($"/api/items/{whole}", Ct);
        using var onlyLost = await Open(client);
        Assert.Equal("missing.txt", Assert.Single(Unzip(await onlyLost.Content.ReadAsByteArrayAsync(Ct))).Name);
    }

    [Fact]
    public async Task A_user_exports_one_zip_at_a_time()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        using var other = api.CreateClient(Users.New());
        await SendLargeFiles(client);
        await FileTests.SendFile(other, [1], "x");

        using (var first = await Open(client))
        {
            using var refused = await Open(client);

            Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
            Assert.Equal(TimeSpan.FromSeconds(30), refused.Headers.RetryAfter?.Delta);
            Fixtures.AssertMatches("problems/too-many-requests.json", await refused.ReadJson(), "detail");

            // Another user isn't held up, nor the rest of what this one does
            using var others = await Open(other);
            Assert.Single(Unzip(await others.Content.ReadAsByteArrayAsync(Ct)));
            Assert.Equal(HttpStatusCode.OK, (await client.GetAsync("/api/me/export", Ct)).StatusCode);

            Assert.Equal(3, Unzip(await first.Content.ReadAsByteArrayAsync(Ct)).Count);
        }

        await FileTests.Eventually(() => Running(api) == 0);
        using var again = await Open(client);
        Assert.Equal(HttpStatusCode.OK, again.StatusCode);
    }

    [Fact]
    public async Task An_export_ends_when_its_client_leaves_and_is_no_error()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        await SendLargeFiles(client);

        using (var response = await Open(client))
        await using (var body = await response.Content.ReadAsStreamAsync(Ct))
        {
            await body.ReadExactlyAsync(new byte[1000], Ct);
            Assert.Equal(1, Running(api));
        }

        await FileTests.Eventually(() => Running(api) == 0);
        Assert.Equal(7, (await logs.WaitForRequests(7)).Count);
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task An_export_whose_client_stops_reading_is_given_up_and_is_no_error()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, new() { ["Files:IdleTimeout"] = "00:00:03" }, logs);
        using var client = api.CreateClient(Users.New());
        await SendLargeFiles(client);

        using var response = await Open(client);
        await using var body = await response.Content.ReadAsStreamAsync(Ct);
        await body.ReadExactlyAsync(new byte[1000], Ct);

        await FileTests.Eventually(() => Running(api) == 0);
        await AssertBreaksOff(response, body, 1000);
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);

        // The user's place is free again
        using var again = await Open(client);
        Assert.Equal(3, Unzip(await again.Content.ReadAsByteArrayAsync(Ct)).Count);
    }

    [Fact]
    public void A_place_that_was_left_twice_is_only_given_back_once()
    {
        var exports = new ExportsInProgress();
        var user = Guid.NewGuid();
        var first = exports.TryStart(user);
        Assert.NotNull(first);
        Assert.Null(exports.TryStart(user));

        first.Dispose();
        using var second = exports.TryStart(user);
        Assert.NotNull(second);
        first.Dispose();

        Assert.Null(exports.TryStart(user));
        Assert.Equal(1, exports.Count);
    }

    internal static Task<HttpResponseMessage> Open(HttpClient client) =>
        client.GetAsync(Path, HttpCompletionOption.ResponseHeadersRead, Ct);

    /// <summary>
    ///     Three files, far larger together than what is on its way between the server and a client that doesn't read.
    ///     Returns their items' ids, the oldest first.
    /// </summary>
    private static async Task<List<string>> SendLargeFiles(HttpClient client)
    {
        var ids = new List<string>();

        for (var i = 0; i < 3; i++)
            ids.Add(FileTests.Id(await FileTests.SendFile(client, new byte[20 * MB], $"large {i}")));

        return ids;
    }

    private static List<(string Name, string Comment, byte[] Bytes)> Unzip(byte[] bytes)
    {
        using var zip = new ZipArchive(new MemoryStream(bytes));

        return
        [
            .. zip.Entries.Select(entry =>
            {
                using var stream = entry.Open();
                var content = new MemoryStream();
                stream.CopyTo(content);

                return (entry.FullName, entry.Comment, content.ToArray());
            }),
        ];
    }

    /// <summary>The rest of the body ends in an error, short of its length, and what came of it opens as no zip.</summary>
    private static async Task AssertBreaksOff(HttpResponseMessage response, Stream body, int alreadyRead)
    {
        var received = new MemoryStream();
        await Assert.ThrowsAnyAsync<IOException>(() => body.CopyToAsync(received, Ct));

        Assert.True(alreadyRead + received.Length < response.Content.Headers.ContentLength);
        Assert.Throws<InvalidDataException>(() => new ZipArchive(received));
    }

    private static int Running(ApiFactory api) => api.Services.GetRequiredService<ExportsInProgress>().Count;

    /// <summary>Where the bytes of a file item are.</summary>
    private static async Task<string> OnDisk(ApiFactory api, HttpClient client, string itemId)
    {
        Assert.True(api.Services.GetRequiredService<PublicIds>().TryDecode(itemId, out var id));
        var sent = await api.Services.GetRequiredService<StoredFiles>().Sent(await FileTests.UserId(api, client), Ct);

        return System.IO.Path.Combine(api.FilesRoot, sent.Single(f => f.ItemId == id).Id.ToString("N"));
    }

    private static async Task<HttpResponseMessage> DeleteAccount(HttpClient client)
    {
        var userId = FileTests.Id(await (await client.GetAsync("/api/me", Ct)).ReadJson());

        using var request = new HttpRequestMessage(HttpMethod.Delete, "/api/me") { Content = JsonContent.Create(new { userId }) };

        return await client.SendAsync(request, Ct);
    }
}

/// <summary>What a large export does to the API's memory. Alone, since it counts what the whole process allocates.</summary>
[Collection(nameof(FileExportMemoryTests))]
public sealed class FileExportMemoryTests(ApiFixture fixture)
{
    private const int MB = 1024 * 1024;

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task A_large_export_is_never_in_memory()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());

        for (var i = 0; i < 3; i++)
            await FileTests.SendFile(client, new byte[100 * MB], $"huge {i}");

        // The first export pays for what is made once
        await Read(client);
        var before = GC.GetTotalAllocatedBytes(precise: true);

        var length = await Read(client);

        // Every byte the API or this client keeps on the heap has to be allocated first, so this bounds what either ever
        // held of the 300 MB
        var allocated = GC.GetTotalAllocatedBytes(precise: true) - before;
        Assert.True(length > 300 * MB, $"{length} bytes were exported");
        Assert.True(allocated < 30 * MB, $"{allocated} bytes were allocated to export {length}");
    }

    private static async Task<long> Read(HttpClient client)
    {
        using var response = await FileExportTests.Open(client);
        await using var body = await response.Content.ReadAsStreamAsync(Ct);
        var buffer = new byte[64 * 1024];
        long length = 0;

        while (await body.ReadAsync(buffer, Ct) is > 0 and var read)
            length += read;

        Assert.Equal(response.Content.Headers.ContentLength, length);

        return length;
    }
}

[CollectionDefinition(nameof(FileExportMemoryTests), DisableParallelization = true)]
public sealed class FileExportMemoryCollection;
