using System.Net;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Passel.Api.Files;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     The sweep (decision 0019): it deletes uploads never sent and bytes that nothing refers to, and leaves everything
///     else alone, an upload in progress above all.
/// </summary>
/// <remarks>Each test has a database of its own: a sweep deletes every user's unsent uploads.</remarks>
public sealed class FileSweeperTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task An_upload_not_sent_within_an_hour_is_deleted_and_a_sent_file_never_is()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = FileTests.Start(database.Admin, []);
        using var client = api.CreateClient(Users.New());
        var sent = await FileTests.SendFile(client, [1], "sent");
        var old = FileTests.Id(await (await FileTests.Upload(client, [2])).ReadJson());

        // Both an hour and a minute old: the sent one stays however old it is
        await database.Execute(database.Admin, "update passel.file set created_at = now() - interval '61 minutes'");
        Age(FileTests.Kept(api), TimeSpan.FromMinutes(61));
        var fresh = FileTests.Id(await (await FileTests.Upload(client, [3])).ReadJson());

        await FileTests.Sweeper(api).Sweep(Ct);

        Assert.Equal(2, FileTests.Kept(api).Length);
        Assert.Equal([1], await client.GetByteArrayAsync($"/api/items/{FileTests.Id(sent)}/file", Ct));
        Assert.Equal(HttpStatusCode.BadRequest, (await FileTests.Send(client, old, "too late")).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await FileTests.Send(client, fresh, "in time")).StatusCode);
        Assert.Equal(2, await api.Services.GetRequiredService<StoredFiles>()
            .Used(await FileTests.UserId(api, client), Ct));
    }

    [Fact]
    public async Task Bytes_that_nothing_refers_to_are_deleted_once_they_are_an_hour_old()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(database.Admin, [], logs);
        using var client = api.CreateClient(Users.New());
        await FileTests.SendFile(client, [1], "sent");
        var sent = Assert.Single(FileTests.Kept(api));

        // What a crash can leave: a file that never got its row, and half an upload. Something else's file isn't touched
        var temps = Directory.CreateDirectory(Path.Combine(api.FilesRoot, "tmp")).FullName;
        var orphan = Write(api.FilesRoot, Guid.CreateVersion7().ToString("N"));
        var half = Write(temps, Guid.CreateVersion7().ToString("N"));
        var foreign = Write(api.FilesRoot, "lost+found.txt");
        Age([sent, orphan, half, foreign], TimeSpan.FromMinutes(61));
        var newOrphan = Write(api.FilesRoot, Guid.CreateVersion7().ToString("N"));
        var newHalf = Write(temps, Guid.CreateVersion7().ToString("N"));

        await FileTests.Sweeper(api).Sweep(Ct);

        Assert.Equal(new[] { sent, foreign, newOrphan }.Order(), FileTests.Kept(api).Order());
        Assert.Equal([newHalf], FileTests.Temps(api));
        Assert.Contains(logs.All, e => e.Category == typeof(FileSweeper).FullName && e.Level == LogLevel.Information &&
                                       e.Rendered.Contains("2 files that nothing refers to"));
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Warning && e.Category.StartsWith("Passel.Api.Files"));
    }

    [Fact]
    public async Task A_thumbnail_stays_for_as_long_as_its_file_and_goes_when_that_is_gone()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = FileTests.Start(database.Admin, []);
        using var client = api.CreateClient(Users.New());
        await FileTests.SendFile(client, [1], "sent");
        await FileTests.Upload(client, [2]);
        var storage = api.Services.GetRequiredService<FileStorage>();
        var ids = FileTests.Kept(api).Select(f => Guid.ParseExact(Path.GetFileName(f), "N")).ToList();

        foreach (var id in ids)
            Assert.True(await storage.KeepThumbnail(id, [7]));

        // As a restore of a backup from before its file was sent, or a delete that failed half-way, could leave one
        Write(Path.Combine(api.FilesRoot, "tmp"), Guid.CreateVersion7().ToString("N"));
        Age([.. FileTests.Kept(api), .. FileTests.Temps(api)], TimeSpan.FromDays(400));
        await database.Execute(database.Admin, "update passel.file set created_at = now() - interval '61 minutes'");

        await FileTests.Sweeper(api).Sweep(Ct);

        // The unsent upload went, and its thumbnail with it
        var kept = Path.GetFileName(Assert.Single(FileTests.Kept(api)));
        var thumbnail = Assert.Single(FileTests.Temps(api));
        Assert.Equal(kept, Path.GetFileName(thumbnail));
        Assert.Equal([7], await File.ReadAllBytesAsync(thumbnail, Ct));
    }

    [Fact]
    public async Task A_file_that_no_thumbnail_could_be_made_of_is_tried_again_after_a_day()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = FileTests.Start(database.Admin, []);
        using var client = api.CreateClient(Users.New());
        await FileTests.SendFile(client, [1], "sent");
        var storage = api.Services.GetRequiredService<FileStorage>();
        var id = Guid.ParseExact(Path.GetFileName(Assert.Single(FileTests.Kept(api))), "N");
        await storage.KeepThumbnail(id, []);

        Age(FileTests.Temps(api), TimeSpan.FromHours(23));
        await FileTests.Sweeper(api).Sweep(Ct);
        Assert.Empty(Assert.IsType<byte[]>(storage.ReadThumbnail(id)));

        Age(FileTests.Temps(api), TimeSpan.FromHours(25));
        await FileTests.Sweeper(api).Sweep(Ct);
        Assert.Null(storage.ReadThumbnail(id));
        Assert.Single(FileTests.Kept(api));
    }

    [Fact]
    public async Task An_upload_in_progress_survives_a_sweep()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = FileTests.Start(database.Admin, []);
        var user = Users.New();
        using var client = api.CreateClient(user);

        await using var upload = await RawUpload.Start(api, user, 2000);
        await upload.Send(new byte[1000]);
        await FileTests.Eventually(() => FileTests.Temps(api).Length == 1);

        // Quiet for far longer than an upload may be, but not for the hour that makes it nobody's
        Age(FileTests.Temps(api), TimeSpan.FromMinutes(55));
        await FileTests.Sweeper(api).Sweep(Ct);
        Assert.Single(FileTests.Temps(api));

        await upload.Send(new byte[1000]);
        var (status, _) = await upload.Response();

        Assert.Equal(201, status);
        await FileTests.Sweeper(api).Sweep(Ct);
        Assert.Single(FileTests.Kept(api));
    }

    [Fact]
    public async Task Sends_that_race_the_sweep_either_win_whole_or_lose_whole()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = FileTests.Start(database.Admin, []);
        using var client = api.CreateClient(Users.New());

        for (var round = 0; round < 10; round++)
        {
            var upload = FileTests.Id(await (await FileTests.Upload(client, [1])).ReadJson());
            await database.Execute(database.Admin,
                "update passel.file set created_at = now() - interval '61 minutes' where item_id is null");

            var send = FileTests.Send(client, upload, "x");
            var sweep = FileTests.Sweeper(api).Sweep(Ct);
            using var answer = await send;
            await sweep;

            if (answer.StatusCode == HttpStatusCode.Created)
                Assert.Equal([1], await client.GetByteArrayAsync(
                    $"/api/items/{FileTests.Id(await answer.ReadJson())}/file", Ct));
            else
                Assert.Equal(HttpStatusCode.BadRequest, answer.StatusCode);
        }

        var rows = await database.Query(database.Admin, "select count(*)::text from passel.file");
        Assert.Equal([$"{FileTests.Kept(api).Length}"], rows);
    }

    [Fact]
    public async Task The_sweep_runs_by_itself()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = FileTests.Start(database.Admin, new()
        {
            ["Files:SweepInterval"] = "00:00:00.2",
            ["Files:UnsentLifetime"] = "00:00:00.5",
        });
        using var client = api.CreateClient(Users.New());
        await FileTests.Upload(client, [1]);

        await FileTests.Eventually(() => FileTests.Kept(api).Length == 0);
    }

    private static string Write(string directory, string name)
    {
        var path = Path.Combine(directory, name);
        File.WriteAllBytes(path, [1, 2, 3]);

        return path;
    }

    private static void Age(IEnumerable<string> files, TimeSpan age)
    {
        foreach (var file in files)
            File.SetLastWriteTimeUtc(file, DateTime.UtcNow - age);
    }
}
