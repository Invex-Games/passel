using System.Text;
using System.Threading.Channels;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>One frame of a server-sent events stream, and its text as it arrived.</summary>
internal sealed record SseEvent(string? Name, string Data, string? Retry, string Raw);

/// <summary>
///     Reads an open <c>/api/events</c> response frame by frame, with the specification's parsing rules for the parts
///     the API uses. A background task reads the body into a queue, so a read that times out doesn't cancel (and so
///     abort) the response; every read has a timeout, so a missing event fails the test instead of hanging it.
/// </summary>
internal sealed class EventStream : IAsyncDisposable
{
    private readonly HttpResponseMessage _response;
    private readonly Channel<SseEvent> _frames = Channel.CreateUnbounded<SseEvent>();
    private readonly CancellationTokenSource _stop = new();
    private readonly Task _pump;

    private EventStream(HttpResponseMessage response, Stream body)
    {
        _response = response;
        _pump = Pump(new(body, Encoding.UTF8), _stop.Token);
    }

    public HttpResponseMessage Response => _response;

    public static async Task<EventStream> Open(HttpClient client, CancellationToken cancellationToken)
    {
        var response = await client.GetAsync("/api/events", HttpCompletionOption.ResponseHeadersRead,
            cancellationToken);

        response.EnsureSuccessStatusCode();

        return new(response, await response.Content.ReadAsStreamAsync(cancellationToken));
    }

    /// <summary>The next event, skipping pings unless <paramref name="includePings" />.</summary>
    public async Task<SseEvent> Next(bool includePings = false, TimeSpan? timeout = null)
    {
        // One deadline for the whole call: skipped pings must not restart it
        var limit = timeout ?? TimeSpan.FromSeconds(10);
        var until = DateTime.UtcNow + limit;

        while (true)
        {
            var left = until - DateTime.UtcNow;

            if (left <= TimeSpan.Zero)
                throw new TimeoutException($"No event within {limit}");

            var next = await NextFrame(left);

            if (next.Name != "ping" || includePings)
                return next;
        }
    }

    /// <summary>Asserts that no event other than a ping arrives within <paramref name="wait" />.</summary>
    public async Task AssertQuiet(TimeSpan wait)
    {
        var until = DateTime.UtcNow + wait;

        while (until - DateTime.UtcNow is { Ticks: > 0 } left)
        {
            SseEvent frame;

            try
            {
                frame = await NextFrame(left);
            }
            catch (TimeoutException)
            {
                return;
            }

            Assert.True(frame.Name == "ping", $"Expected no event, got {frame.Raw}");
        }
    }

    /// <summary>Asserts that the server closes the stream within <paramref name="timeout" />.</summary>
    public async Task AssertEnds(TimeSpan timeout)
    {
        using var cts = new CancellationTokenSource(timeout);

        try
        {
            // Drain the frames and ignore them: only the end of the stream matters here
            await foreach (var frame in _frames.Reader.ReadAllAsync(cts.Token))
                _ = frame;
        }
        catch (OperationCanceledException)
        {
            Assert.Fail("The stream didn't end");
        }
    }

    public async ValueTask DisposeAsync()
    {
        await _stop.CancelAsync();
        _response.Dispose();
        await _pump.ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
        _stop.Dispose();
    }

    private async Task<SseEvent> NextFrame(TimeSpan timeout)
    {
        using var cts = new CancellationTokenSource(timeout);

        try
        {
            return await _frames.Reader.ReadAsync(cts.Token);
        }
        catch (OperationCanceledException)
        {
            throw new TimeoutException($"No event within {timeout}");
        }
        catch (ChannelClosedException)
        {
            throw new EndOfStreamException("The stream ended");
        }
    }

    private async Task Pump(StreamReader reader, CancellationToken cancellationToken)
    {
        string? name = null;
        string? retry = null;
        var data = new List<string>();
        var raw = new StringBuilder();

        try
        {
            while (await reader.ReadLineAsync(cancellationToken) is { } line)
            {
                raw.Append(line).Append('\n');

                if (line.Length == 0)
                {
                    if (name is not null || data.Count > 0 || retry is not null)
                        _frames.Writer.TryWrite(new(name, string.Join('\n', data), retry, raw.ToString()));

                    name = retry = null;
                    data.Clear();
                    raw.Clear();

                    continue;
                }

                if (line.StartsWith(':'))
                    continue;

                var colon = line.IndexOf(':');
                var field = colon < 0 ? line : line[..colon];
                var value = colon < 0 ? "" : line[(colon + 1)..];

                if (value.StartsWith(' '))
                    value = value[1..];

                switch (field)
                {
                    case "event":
                        name = value;

                        break;

                    case "data":
                        data.Add(value);

                        break;

                    case "retry":
                        retry = value;

                        break;
                }
            }
        }
        catch (Exception ex) when (ex is IOException or OperationCanceledException or ObjectDisposedException)
        {
            // The stream was closed, by either side
        }
        finally
        {
            _frames.Writer.TryComplete();
            reader.Dispose();
        }
    }
}
