using System.Globalization;
using System.Net;

namespace Passel.Api.Health;

/// <summary>
///     <c>healthcheck</c>: the container's health check, for an image with no shell, curl or wget. It asks the running
///     API's <c>/api/health</c> on this host, and exits 0 when it answers 200, or prints why not and exits 1. It builds
///     no host and reads no configuration, so it needs none of the API's settings or secrets.
/// </summary>
internal static class HealthCheckCommand
{
    public const string Name = "healthcheck";

    /// <summary>ASP.NET Core's port when <c>ASPNETCORE_HTTP_PORTS</c> is unset, as in the .NET container images.</summary>
    private const int DefaultPort = 8080;

    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(5);

    /// <summary>Runs the check against the first port in <paramref name="httpPorts" />, a <c>;</c>-separated list.</summary>
    public static async Task<int> RunAsync(string? httpPorts, TextWriter error)
    {
        if (Port(httpPorts) is not { } port)
        {
            await error.WriteLineAsync($"healthcheck: ASPNETCORE_HTTP_PORTS ({httpPorts}) doesn't start with a port");

            return 1;
        }

        var url = $"http://localhost:{port.ToString(CultureInfo.InvariantCulture)}/api/health";

        using var client = new HttpClient(new SocketsHttpHandler { UseProxy = false }) { Timeout = Timeout };

        try
        {
            using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);

            if (response.StatusCode == HttpStatusCode.OK)
                return 0;

            await error.WriteLineAsync(
                $"healthcheck: {url} answered {(int)response.StatusCode} {response.ReasonPhrase}");
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            var reason = ex is TaskCanceledException
                ? $"no answer within {Timeout.TotalSeconds:0} seconds"
                : OneLine(ex.Message);

            await error.WriteLineAsync($"healthcheck: {url} failed: {reason}");
        }

        return 1;
    }

    /// <summary>The first port in a <c>;</c>-separated list, the default when there is none, or null when it isn't one.</summary>
    internal static int? Port(string? httpPorts)
    {
        var first = httpPorts?.Split(';', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .FirstOrDefault();

        if (first is null)
            return DefaultPort;

        return int.TryParse(first, NumberStyles.None, CultureInfo.InvariantCulture, out var port) && port is > 0 and <= 65535
            ? port
            : null;
    }

    private static string OneLine(string text) =>
        string.Join(' ', text.Split((char[])['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
}
