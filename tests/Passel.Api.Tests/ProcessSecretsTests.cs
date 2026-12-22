using System.Diagnostics;
using Passel.Api.Tests.Infrastructure;
using SkiaSharp;

namespace Passel.Api.Tests;

/// <summary>That no other process of the API's user, such as one that decodes a hostile image, can read its secrets.</summary>
public sealed class ProcessSecretsTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Another_process_of_the_same_user_cannot_read_the_environment()
    {
        Assert.SkipUnless(OperatingSystem.IsLinux(), "Production runs on Linux, and /proc is Linux's");

        // This process is the API's too: the tests run it in their own
        ProcessSecrets.Hide();

        using var other = Process.Start(new ProcessStartInfo("cat", [$"/proc/{Environment.ProcessId}/environ"])
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        })!;

        var read = await other.StandardOutput.ReadToEndAsync(Ct);
        await other.WaitForExitAsync(Ct);

        Assert.NotEqual(0, other.ExitCode);
        Assert.Empty(read);

        // The processes it starts aren't closed to it: it watches their memory, and stops one that takes too much
        await using var api = FileTests.Start(fixture.ConnectionString, new() { ["Thumbnails:MaxMemoryBytes"] = "1000000" });
        using var client = api.CreateClient(Users.New());
        var item = await FileTests.SendFile(client, Pictures.Photo(3000, 3000, SKEncodedImageFormat.Png), "x.png");
        using var thumbnail = await client.GetAsync($"/api/items/{FileTests.Id(item)}/thumbnail", Ct);
        Assert.Equal(System.Net.HttpStatusCode.NotFound, thumbnail.StatusCode);
    }
}
