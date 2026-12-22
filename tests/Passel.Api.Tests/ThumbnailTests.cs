using System.Diagnostics;
using System.Net;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Passel.Api.Files;
using Passel.Api.Tests.Infrastructure;
using Passel.Api.Users;
using SkiaSharp;

namespace Passel.Api.Tests;

/// <summary>
///     Thumbnails (decision 0019): what they look like, whose they are, when they go, and that no image, however it was
///     made, takes the API down.
/// </summary>
public sealed class ThumbnailTests(ApiFixture fixture)
{
    private const int Side = ThumbnailImage.Side;

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Theory]
    [InlineData(SKEncodedImageFormat.Jpeg, "image/jpeg")]
    [InlineData(SKEncodedImageFormat.Png, "image/png")]
    [InlineData(SKEncodedImageFormat.Webp, "image/webp")]
    public async Task An_image_has_a_small_picture_that_no_browser_runs_or_keeps(SKEncodedImageFormat format, string mediaType)
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var original = Pictures.Photo(3000, 1500, format);
        var item = await FileTests.SendFile(client, original, "holiday");
        Assert.Equal(mediaType, item.GetProperty("mediaType").GetString());

        using var response = await Get(client, item);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("image/webp", response.Content.Headers.ContentType?.ToString());
        Assert.Equal("sandbox", Assert.Single(response.Headers.GetValues("Content-Security-Policy")));
        Assert.Equal("nosniff", Assert.Single(response.Headers.GetValues("X-Content-Type-Options")));
        Assert.True(response.Headers.CacheControl?.NoStore);

        var thumbnail = await response.Content.ReadAsByteArrayAsync(Ct);
        Assert.Equal(thumbnail.Length, response.Content.Headers.ContentLength);
        Assert.InRange(thumbnail.Length, 1, original.Length / 4);
        using var picture = SKBitmap.Decode(thumbnail);
        Assert.Equal((Side, Side / 2), (picture.Width, picture.Height));

        // The same picture: red grows to the right, green downwards
        AssertColor(new(32, 32, 128), picture.GetPixel(Side / 8, Side / 16), 40);
        AssertColor(new(224, 224, 128), picture.GetPixel(Side * 7 / 8, Side * 7 / 16), 40);
    }

    [Theory]
    [InlineData(1500, 3000, Side / 2, Side)]
    [InlineData(40, 30, 40, 30)]
    [InlineData(1, 1, 1, 1)]
    [InlineData(5000, 2, Side, 1)]
    public async Task It_keeps_the_images_shape_and_is_never_larger(int width, int height, int expectedWidth, int expectedHeight)
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.Photo(width, height, SKEncodedImageFormat.Png), "x.png");

        using var picture = SKBitmap.Decode(await Bytes(client, item));

        Assert.Equal((expectedWidth, expectedHeight), (picture.Width, picture.Height));
    }

    [Theory]
    [InlineData("image/gif")]
    [InlineData("image/webp")]
    public async Task An_animation_shows_its_first_frame(string mediaType)
    {
        SKColor[] colors = [SKColors.Red, SKColors.Lime, SKColors.Blue];

        var animation = mediaType == "image/gif"
            ? Pictures.Animation(60, 40, colors)
            : Pictures.Animation(60, 40,
                [.. colors.Select(c => Pictures.Draw(60, 40, SKEncodedImageFormat.Webp, (_, _) => c))]);

        using (var codec = SKCodec.Create(new MemoryStream(animation)))
            Assert.Equal(3, codec.FrameCount);

        using var client = fixture.Api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, animation, "moving");
        Assert.Equal(mediaType, item.GetProperty("mediaType").GetString());

        using var picture = SKBitmap.Decode(await Bytes(client, item));

        Assert.Equal((60, 40), (picture.Width, picture.Height));
        AssertColor(SKColors.Red, picture.GetPixel(30, 20), 12);
    }

    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    [InlineData(3)]
    [InlineData(4)]
    [InlineData(5)]
    [InlineData(6)]
    [InlineData(7)]
    [InlineData(8)]
    public async Task However_the_camera_was_held_it_comes_out_the_right_way_up(int orientation)
    {
        const int width = 96, height = 64;
        var onItsSide = orientation >= 5;

        // The image as the camera stored it: which of its pixels is the upright one's (x, y), by EXIF's definition
        var stored = Pictures.Draw(onItsSide ? height : width, onItsSide ? width : height, SKEncodedImageFormat.Jpeg,
            (storedX, storedY) =>
            {
                var (x, y) = orientation switch
                {
                    1 => (storedX, storedY),
                    2 => (width - 1 - storedX, storedY),
                    3 => (width - 1 - storedX, height - 1 - storedY),
                    4 => (storedX, height - 1 - storedY),
                    5 => (storedY, storedX),
                    6 => (width - 1 - storedY, storedX),
                    7 => (width - 1 - storedY, height - 1 - storedX),
                    _ => (storedY, height - 1 - storedX),
                };

                return Corner(x < width / 2, y < height / 2);
            });

        using var client = fixture.Api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.WithMetadata(stored, orientation), "photo.jpg");
        using var picture = SKBitmap.Decode(await Bytes(client, item));

        Assert.Equal((width, height), (picture.Width, picture.Height));

        foreach (var (left, top) in new[] { (true, true), (false, true), (true, false), (false, false) })
            AssertColor(Corner(left, top),
                picture.GetPixel(left ? width / 4 : width * 3 / 4, top ? height / 4 : height * 3 / 4), 30);

        static SKColor Corner(bool left, bool top) => (left, top) switch
        {
            (true, true) => SKColors.Red,
            (false, true) => SKColors.Lime,
            (true, false) => SKColors.Blue,
            _ => SKColors.White,
        };
    }

    [Fact]
    public async Task Nothing_of_the_originals_metadata_is_in_it()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        using var profile = SKColorSpace.CreateRgb(SKColorSpaceTransferFn.Srgb, SKColorSpaceXyz.DisplayP3);
        var jpeg = Pictures.Draw(200, 100, SKEncodedImageFormat.Jpeg, (_, _) => new(200, 100, 100), 95, profile);
        var original = Pictures.WithMetadata(jpeg, orientation: 1);
        Assert.True(original.AsSpan().IndexOf("ICC_PROFILE"u8) > 0);
        var item = await FileTests.SendFile(client, original, "home.jpg");

        var thumbnail = await Bytes(client, item);

        // The picture and nothing else, in one of WebP's three forms
        Assert.All(Pictures.Chunks(thumbnail), c => Assert.Contains(c, new[] { "VP8 ", "VP8L", "VP8X", "ALPH" }));
        Assert.True(thumbnail.AsSpan().IndexOf(System.Text.Encoding.ASCII.GetBytes(Pictures.Secret)) < 0);

        // Its colours are Display P3's, which without the profile would come out too pale
        using var picture = SKBitmap.Decode(thumbnail);
        AssertColor(new(212, 95, 97), picture.GetPixel(100, 50), 5);
    }

    [Fact]
    public async Task What_is_transparent_stays_transparent()
    {
        using var client = fixture.Api.CreateClient(Users.New());
        var png = Pictures.Draw(2000, 1000, SKEncodedImageFormat.Png,
            (x, _) => x < 1000 ? SKColors.Transparent : new(200, 40, 40));
        var item = await FileTests.SendFile(client, png, "logo.png");

        using var picture = SKBitmap.Decode(await Bytes(client, item));

        Assert.Equal(0, picture.GetPixel(100, 250).Alpha);
        Assert.Equal(255, picture.GetPixel(900, 250).Alpha);
        AssertColor(new(200, 40, 40), picture.GetPixel(900, 250), 12);
    }

    [Fact]
    public async Task Only_the_owner_gets_it_and_the_answer_does_not_tell_that_it_exists()
    {
        using var owner = fixture.Api.CreateClient(Users.New());
        using var other = fixture.Api.CreateClient(Users.New());
        using var nobody = fixture.Api.CreateClient(null);
        var item = await FileTests.SendFile(owner, Pictures.Photo(100, 100, SKEncodedImageFormat.Jpeg), "x.jpg");

        // Before it is made, and after
        for (var i = 0; i < 2; i++)
        {
            await AssertNone(await Get(other, item));
            Assert.Equal(HttpStatusCode.Unauthorized, (await Get(nobody, item)).StatusCode);
            Assert.Equal(HttpStatusCode.OK, (await Get(owner, item)).StatusCode);
        }

        foreach (var id in new[] { "nothing", "Vc5hB2nK8sJ4dF7gR3tY9wQe", "%2e%2e" })
            Assert.Equal(HttpStatusCode.NotFound, (await owner.GetAsync($"/api/items/{id}/thumbnail", Ct)).StatusCode);
    }

    [Fact]
    public async Task What_is_no_image_has_none_and_starts_no_process()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());

        using var text = new StringContent("""{ "kind": "note", "text": "x" }""",
            new System.Net.Http.Headers.MediaTypeHeaderValue("application/json"));
        var note = await (await client.PostAsync("/api/items", text, Ct)).ReadJson();

        // A HEIC photo's first bytes, a TIFF's, text and nothing
        foreach (var item in new[]
                 {
                     note,
                     await FileTests.SendFile(client, "\0\0\0\u0018ftypheic\0\0\0\0mif1heic"u8.ToArray(), "x.heic"),
                     await FileTests.SendFile(client, "II*\0 and so on"u8.ToArray(), "x.tif"),
                     await FileTests.SendFile(client, "<svg xmlns='http://www.w3.org/2000/svg'/>"u8.ToArray(), "x.svg"),
                     await FileTests.SendFile(client, [], "empty.png"),
                 })
            await AssertNone(await Get(client, item));

        // Not even the note that there is none
        Assert.Empty(FileTests.Temps(api));
    }

    public static TheoryData<string> Hostile =>
    [
        "a JPEG cut short", "a PNG cut short", "a WebP cut short", "a GIF cut short", "a PNG that is noise after its header",
        "a JPEG that claims 4 gigapixels", "a PNG that claims 4 gigapixels", "a PNG of 64 megapixels in 70 KB",
        "a PNG that claims more than it has", "only a JPEG's first bytes",
    ];

    [Theory]
    [MemberData(nameof(Hostile))]
    public async Task A_damaged_or_hostile_image_has_none_for_good_and_harms_nothing(string what)
    {
        var small = Pictures.Photo(400, 300, SKEncodedImageFormat.Png);
        var jpeg = Pictures.Photo(400, 300, SKEncodedImageFormat.Jpeg);

        var bytes = what switch
        {
            "a JPEG cut short" => jpeg[..(jpeg.Length / 2)],
            "a PNG cut short" => small[..(small.Length / 2)],
            "a WebP cut short" => Pictures.Photo(400, 300, SKEncodedImageFormat.Webp)[..^500],
            "a GIF cut short" => Pictures.Animation(60, 40, SKColors.Red)[..^1000],
            "a PNG that is noise after its header" => [.. small[..60], .. new Random(1).GetItems(Enumerable.Range(0, 256).Select(i => (byte)i).ToArray(), 50_000)],
            "a JPEG that claims 4 gigapixels" => Pictures.ClaimSize(jpeg, 65_500, 65_500),
            "a PNG that claims 4 gigapixels" => Pictures.Bomb(65_000, 65_000, rows: 10),
            "a PNG of 64 megapixels in 70 KB" => Pictures.Bomb(8_000, 8_000, rows: 8_000),
            "a PNG that claims more than it has" => Pictures.Bomb(7_000, 7_000, rows: 10),
            _ => [0xFF, 0xD8, 0xFF],
        };

        Assert.InRange(bytes.Length, 1, 200_000);
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, bytes, "x");

        await AssertNone(await Get(client, item));

        // The finding is kept, so asking again costs nothing
        Assert.Equal(0, new FileInfo(Assert.Single(FileTests.Temps(api))).Length);
        await AssertNone(await Get(client, item));

        // Such a file is anyone's to send, so it alerts nobody
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
        Assert.Equal(bytes, await client.GetByteArrayAsync($"/api/items/{FileTests.Id(item)}/file", Ct));
        Assert.Single((await (await client.GetAsync("/api/items", Ct)).ReadJson()).GetProperty("items").EnumerateArray());
    }

    [Fact]
    public async Task An_image_at_the_limit_has_one()
    {
        // 49 megapixels of black: 50 KB, and 196 MB once it is decoded
        using var client = fixture.Api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.Bomb(7_000, 7_000, rows: 7_000), "black.png");

        using var picture = SKBitmap.Decode(await Bytes(client, item));

        Assert.Equal((Side, Side), (picture.Width, picture.Height));
    }

    [Fact]
    public async Task A_progressive_image_has_one_until_it_would_take_too_much_memory()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());

        var small = await FileTests.SendFile(client, Pictures.ProgressiveBomb(4_000, 3_000), "small.jpg");
        using var picture = SKBitmap.Decode(await Bytes(client, small));
        Assert.Equal((Side, Side * 3 / 4), (picture.Width, picture.Height));
        AssertColor(new(128, 128, 128), picture.GetPixel(500, 400), 2);

        // As many pixels as are allowed, so only the watch on the process's memory stops it: 1.6 GB from 1.6 MB
        var large = await FileTests.SendFile(client, Pictures.ProgressiveBomb(16_384, 16_384), "large.jpg");
        await AssertNone(await Get(client, large));
        Assert.Contains("too much memory",
            Assert.Single(logs.All, e => e.Category == typeof(ThumbnailProcess).FullName).Rendered);
    }

    [Fact]
    public async Task A_stopped_process_is_gone_before_the_next_one_gets_its_place()
    {
        Assert.SkipUnless(OperatingSystem.IsLinux(), "It looks for the process in /proc");
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        var path = Path.Combine(Directory.CreateDirectory(api.FilesRoot).FullName, "large.jpg");
        await File.WriteAllBytesAsync(path, Pictures.ProgressiveBomb(16_384, 16_384), Ct);

        // Stopped for its memory, of which it has hundreds of megabytes to give back
        var making = api.Services.GetRequiredService<ThumbnailProcess>().Make(Guid.NewGuid(), path, Ct);
        string? process = null;
        await FileTests.Eventually(() => (process = Directory.EnumerateDirectories("/proc").FirstOrDefault(Runs)) is not null);

        Assert.Null(await making);
        Assert.False(Directory.Exists(process));

        bool Runs(string directory)
        {
            try
            {
                return File.ReadAllText(Path.Combine(directory, "cmdline")).Contains(path);
            }
            // Not a process, or one that has just ended
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                return false;
            }
        }
    }

    [Theory]
    [InlineData("Thumbnails:Timeout", "00:00:00.001", "time")]
    [InlineData("Thumbnails:MaxMemoryBytes", "1000000", "memory")]
    public async Task One_that_takes_too_long_or_too_much_memory_is_stopped(string setting, string value, string limit)
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, new() { [setting] = value }, logs);
        using var client = api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.Photo(3000, 3000, SKEncodedImageFormat.Png), "secret name.png");

        await AssertNone(await Get(client, item));

        var entry = Assert.Single(logs.All, e => e.Category == typeof(ThumbnailProcess).FullName);
        Assert.Equal(LogLevel.Warning, entry.Level);
        Assert.Contains($"too much {limit}", entry.Rendered);
        Assert.DoesNotContain(logs.All, e => e.Rendered.Contains("secret name"));
        Assert.Equal(0, new FileInfo(Assert.Single(FileTests.Temps(api))).Length);
        Assert.Equal(HttpStatusCode.OK, (await client.GetAsync("/api/health", Ct)).StatusCode);
    }

    [Fact]
    public async Task It_is_made_once_and_then_kept()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.Photo(1200, 900, SKEncodedImageFormat.Jpeg), "x.jpg");
        Assert.Empty(FileTests.Temps(api));

        // Every device of the user's asks at once when an item arrives
        var all = await Task.WhenAll(Enumerable.Range(0, 20).Select(_ => Bytes(client, item)));

        Assert.All(all, one => Assert.Equal(all[0], one));
        var kept = Assert.Single(FileTests.Temps(api));
        Assert.Equal(all[0], await File.ReadAllBytesAsync(kept, Ct));
        Assert.Equal(Path.GetFileName(Assert.Single(FileTests.Kept(api))), Path.GetFileName(kept));

        // Served as it is kept, not made again
        await File.WriteAllBytesAsync(kept, [1, 2, 3], Ct);
        Assert.Equal([1, 2, 3], await Bytes(client, item));

        // It takes none of the user's room
        Assert.Equal(item.GetProperty("size").GetInt64(), await api.Services.GetRequiredService<StoredFiles>()
            .Used(await FileTests.UserId(api, client), Ct));
    }

    [Fact]
    public async Task One_that_would_take_more_room_than_its_file_is_not_kept()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());

        // Stripes one pixel wide: nothing to a PNG, but a lot once they are scaled down to greys
        var png = Pictures.Draw(1500, 1500, SKEncodedImageFormat.Png,
            (x, y) => (x * x / 700 + y * y / 900) % 2 == 0 ? SKColors.Black : SKColors.White);
        var stripes = await FileTests.SendFile(client, png, "stripes.png");
        var thumbnail = await Bytes(client, stripes);
        Assert.True(thumbnail.Length > Math.Max(png.Length, 4096), $"{thumbnail.Length} for {png.Length}: choose another image");
        Assert.Empty(FileTests.Temps(api));
        Assert.Equal(thumbnail, await Bytes(client, stripes));

        // Two colours in large squares, like a QR code: without loss it is far smaller, and exact
        var code = await FileTests.SendFile(client, Pictures.Draw(290, 290, SKEncodedImageFormat.Png,
            (x, y) => (x / 10 * 7 + y / 10 * 11) % 3 == 0 ? SKColors.Black : SKColors.White), "code.png");
        var exact = await Bytes(client, code);
        Assert.Contains("VP8L", Pictures.Chunks(exact));
        Assert.InRange(exact.Length, 1, 4096);
        Assert.Single(FileTests.Temps(api));
    }

    [Fact]
    public async Task On_a_disk_that_is_nearly_full_it_is_made_but_not_kept()
    {
        await using var roomy = FileTests.Start(fixture.ConnectionString, []);
        var user = Users.New();
        using var sender = roomy.CreateClient(user);
        var item = await FileTests.SendFile(sender, Pictures.Photo(800, 600, SKEncodedImageFormat.Jpeg), "x.jpg");

        await using var full = FileTests.Start(fixture.ConnectionString, new()
        {
            ["Files:Root"] = roomy.FilesRoot,
            ["Files:MinFreeBytes"] = $"{long.MaxValue}",
        });
        using var client = full.CreateClient(user);

        Assert.NotEmpty(await Bytes(client, item));
        Assert.Empty(FileTests.Temps(roomy));
    }

    [Fact]
    public async Task What_the_uploads_have_still_to_write_leaves_no_room_to_keep_it()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        await FileTests.SendFile(client, Pictures.Photo(800, 600, SKEncodedImageFormat.Jpeg), "x.jpg");
        var id = Guid.ParseExact(Path.GetFileName(Assert.Single(FileTests.Kept(api))), "N");
        using var logs = new CapturedLogs();
        using var factory = LoggerFactory.Create(b => b.AddProvider(logs));

        // A disk with 10 MB to spare, all of it promised to an upload
        var disk = new DiskSpace(() => 30_000_000, 20_000_000, factory.CreateLogger<DiskSpace>());
        var thumbnails = ActivatorUtilities.CreateInstance<Thumbnails>(api.Services, disk);
        var upload = disk.Start();
        Assert.True(upload.TryTake(10_000_000));

        Assert.NotNull((await thumbnails.Get(Guid.NewGuid(), id, Ct)).Image);
        Assert.Empty(FileTests.Temps(api));

        // No upload was refused, so none is logged
        Assert.Empty(logs.All);

        upload.Dispose();
        Assert.NotNull((await thumbnails.Get(Guid.NewGuid(), id, Ct)).Image);
        Assert.Single(FileTests.Temps(api));

        // What it took is given back
        using var next = disk.Start();
        Assert.True(next.TryTake(10_000_000));
    }

    [Fact]
    public async Task It_goes_with_its_item_and_with_the_account()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        var first = await FileTests.SendFile(client, Pictures.Photo(300, 200, SKEncodedImageFormat.Jpeg), "1.jpg");
        var second = await FileTests.SendFile(client, Pictures.Photo(300, 200, SKEncodedImageFormat.Jpeg, 1), "2.jpg");
        var broken = await FileTests.SendFile(client, [0xFF, 0xD8, 0xFF], "3.jpg");
        await Task.WhenAll(Bytes(client, first), Bytes(client, second), Get(client, broken));
        Assert.Equal(3, FileTests.Temps(api).Length);

        Assert.Equal(HttpStatusCode.NoContent, (await client.DeleteAsync($"/api/items/{FileTests.Id(first)}", Ct)).StatusCode);
        Assert.Equal(2, FileTests.Temps(api).Length);
        await AssertNone(await Get(client, first));

        await api.Services.GetRequiredService<AccountDeletion>().Delete(await FileTests.UserId(api, client), Ct);
        Assert.Empty(FileTests.Temps(api));
        Assert.Empty(FileTests.Kept(api));
    }

    [Fact]
    public async Task One_that_is_finished_after_its_file_was_deleted_is_not_kept()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());
        await FileTests.SendFile(client, Pictures.Photo(300, 200, SKEncodedImageFormat.Jpeg), "x.jpg");
        var storage = api.Services.GetRequiredService<FileStorage>();
        var id = Guid.ParseExact(Path.GetFileName(Assert.Single(FileTests.Kept(api))), "N");

        Assert.True(await storage.KeepThumbnail(id, [1]));
        Assert.True(await storage.KeepThumbnail(id, [2]));
        Assert.Equal([2], storage.ReadThumbnail(id));

        Assert.True(storage.Delete(id));
        Assert.False(await storage.KeepThumbnail(id, [3]));
        Assert.Empty(FileTests.Temps(api));
    }

    [Fact]
    public async Task Too_many_on_their_way_are_refused_and_a_stop_ends_the_wait()
    {
        // No places at all, so the first one waits for as long as the API runs
        await using var api = FileTests.Start(fixture.ConnectionString,
            new() { ["Thumbnails:AtOnce"] = "0", ["Thumbnails:MaxWaiting"] = "1" });
        using var client = api.CreateClient(Users.New());
        using var neighbour = api.CreateClient(Users.New());
        var thumbnails = api.Services.GetRequiredService<Thumbnails>();
        var first = await FileTests.SendFile(client, Pictures.Photo(30, 20, SKEncodedImageFormat.Jpeg), "1.jpg");
        var second = await FileTests.SendFile(client, Pictures.Photo(30, 20, SKEncodedImageFormat.Jpeg, 1), "2.jpg");
        var theirs = await FileTests.SendFile(neighbour, Pictures.Photo(30, 20, SKEncodedImageFormat.Jpeg), "3.jpg");

        var waiting = Get(client, first);
        await FileTests.Eventually(() => thumbnails.Waiting == 1);
        using var refused = await Get(client, second);

        Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
        Assert.Equal(TimeSpan.FromSeconds(10), refused.Headers.RetryAfter?.Delta);
        Fixtures.AssertMatches("problems/too-many-requests.json", await refused.ReadJson(), "detail");

        // The same one again only joins the wait, and another user has room of their own
        var again = Get(client, first);
        var beside = Get(neighbour, theirs);
        await FileTests.Eventually(() => thumbnails.Waiting == 2);
        Assert.False(waiting.IsCompleted || again.IsCompleted || beside.IsCompleted);

        // A deploy: not a 5xx for each of them, which would alert the owner
        api.Services.GetRequiredService<Microsoft.Extensions.Hosting.IHostApplicationLifetime>().StopApplication();
        Assert.All(await Task.WhenAll(waiting, again, beside),
            r => Assert.Equal(HttpStatusCode.TooManyRequests, r.StatusCode));
        await FileTests.Eventually(() => thumbnails.Waiting == 0);
    }

    [Fact]
    public async Task One_whose_client_gave_up_is_made_all_the_same_and_alerts_nobody()
    {
        using var logs = new CapturedLogs();
        await using var api = FileTests.Start(fixture.ConnectionString, [], logs);
        using var client = api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.Photo(3000, 3000, SKEncodedImageFormat.Png), "x.png");
        var thumbnails = api.Services.GetRequiredService<Thumbnails>();

        // As when its card is scrolled off the screen
        using var gaveUp = CancellationTokenSource.CreateLinkedTokenSource(Ct);
        var request = client.GetAsync($"/api/items/{FileTests.Id(item)}/thumbnail", gaveUp.Token);
        await FileTests.Eventually(() => thumbnails.Waiting == 1);
        await gaveUp.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => request);

        await FileTests.Eventually(() => thumbnails.Waiting == 0);
        Assert.NotEqual(0, new FileInfo(Assert.Single(FileTests.Temps(api))).Length);
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Warning && e.Category.StartsWith("Passel."));
        Assert.DoesNotContain(logs.All, e => e.Level >= LogLevel.Error);
    }

    [Fact]
    public async Task Many_images_at_once_are_all_made_and_the_feed_does_not_wait_for_them()
    {
        await using var api = FileTests.Start(fixture.ConnectionString, []);
        using var client = api.CreateClient(Users.New());

        var items = await Task.WhenAll(Enumerable.Range(0, 12).Select(i =>
            FileTests.SendFile(client, Pictures.Photo(600, 400 + i, SKEncodedImageFormat.Png, i), $"{i}.png")));

        var making = items.Select(i => Bytes(client, i)).ToList();
        var watch = Stopwatch.StartNew();
        using (var feed = await client.GetAsync("/api/items", Ct))
            Assert.Equal(HttpStatusCode.OK, feed.StatusCode);

        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(2) || !making.TrueForAll(m => m.IsCompleted));
        Assert.All(await Task.WhenAll(making), Assert.NotEmpty);
        Assert.Equal(12, FileTests.Temps(api).Length);
        Assert.Equal(0, api.Services.GetRequiredService<Thumbnails>().Waiting);
    }

    [Theory]
    [InlineData(139, true)]
    [InlineData(134, true)]
    [InlineData(137, true)]
    [InlineData(-1073741819, true)]
    [InlineData(ThumbnailCommand.Failed, false)]
    [InlineData(1, false)]
    [InlineData(127, false)]
    [InlineData(145, false)]
    public void A_crash_is_told_from_a_fault_of_the_servers(int exitCode, bool crash) =>
        Assert.Equal(crash, ThumbnailProcess.IsCrash(exitCode));

    private static Task<HttpResponseMessage> Get(HttpClient client, JsonElement item) =>
        client.GetAsync($"/api/items/{FileTests.Id(item)}/thumbnail", Ct);

    private static async Task<byte[]> Bytes(HttpClient client, JsonElement item)
    {
        using var response = await Get(client, item);
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);

        return await response.Content.ReadAsByteArrayAsync(Ct);
    }

    private static async Task AssertNone(HttpResponseMessage response)
    {
        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
        Fixtures.AssertMatches("problems/not-found.json", await response.ReadJson());
        response.Dispose();
    }

    private static void AssertColor(SKColor expected, SKColor actual, int within)
    {
        Assert.InRange(actual.Red, expected.Red - within, expected.Red + within);
        Assert.InRange(actual.Green, expected.Green - within, expected.Green + within);
        Assert.InRange(actual.Blue, expected.Blue - within, expected.Blue + within);
    }
}
