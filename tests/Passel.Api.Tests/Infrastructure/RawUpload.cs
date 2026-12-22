using System.Globalization;
using System.Net.Sockets;
using System.Text;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>
///     An upload written to the socket by hand, so that a test decides when each part of the body goes, and can stop
///     part-way: <c>HttpClient</c> sends the whole body before it reads the response.
/// </summary>
internal sealed class RawUpload : IAsyncDisposable
{
    private readonly TcpClient _tcp;
    private readonly NetworkStream _stream;
    private readonly bool _chunked;

    private RawUpload(TcpClient tcp, bool chunked)
    {
        _tcp = tcp;
        _stream = tcp.GetStream();
        _chunked = chunked;
    }

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    /// <summary>Sends the request's head, as development user <paramref name="user" />.</summary>
    /// <param name="length">The <c>Content-Length</c>, or null to send the body in chunks, with no length declared.</param>
    public static async Task<RawUpload> Start(ApiFactory api, string user, long? length)
    {
        using var client = api.CreateClient(null);
        var address = client.BaseAddress!;
        var tcp = new TcpClient();
        await tcp.ConnectAsync(address.Host, address.Port, Ct);

        var upload = new RawUpload(tcp, length is null);

        var framing = length is { } bytes
            ? $"Content-Length: {bytes.ToString(CultureInfo.InvariantCulture)}\r\n"
            : "Transfer-Encoding: chunked\r\n";

        await upload.WriteText(
            $"POST /api/uploads HTTP/1.1\r\nHost: {address.Authority}\r\nAuthorization: Dev {user}\r\n{framing}\r\n");

        return upload;
    }

    /// <summary>Sends a part of the body.</summary>
    public async Task Send(ReadOnlyMemory<byte> bytes)
    {
        if (_chunked)
            await WriteText($"{bytes.Length:x}\r\n");

        await _stream.WriteAsync(bytes, Ct);

        if (_chunked)
            await WriteText("\r\n");

        await _stream.FlushAsync(Ct);
    }

    /// <summary>Ends a chunked body.</summary>
    public Task End() => WriteText("0\r\n\r\n");

    /// <summary>Drops the connection at once, with a reset, as a client that crashed or lost its network does.</summary>
    public void Abort()
    {
        _tcp.LingerState = new(true, 0);
        _tcp.Close();
    }

    /// <summary>Closes this side only, as a client that gives the upload up does, and still reads.</summary>
    public void CloseSending() => _tcp.Client.Shutdown(SocketShutdown.Send);

    /// <summary>The response's status and everything after its status line, up to the end of a small body.</summary>
    public async Task<(int Status, string Text)> Response()
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(Ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));

        var text = new StringBuilder();
        var buffer = new byte[8192];

        // A problem or an upload's JSON is one object with none inside it, so its brace ends the response
        while (text.ToString() is var soFar && !(soFar.Contains("\r\n\r\n") && soFar.TrimEnd('\r', '\n', '0').EndsWith('}')))
        {
            var read = await _stream.ReadAsync(buffer, timeout.Token);

            if (read == 0)
                break;

            text.Append(Encoding.UTF8.GetString(buffer, 0, read));
        }

        var response = text.ToString();
        Assert.StartsWith("HTTP/1.1 ", response);

        return (int.Parse(response[9..12], CultureInfo.InvariantCulture), response[(response.IndexOf('\n') + 1)..]);
    }

    public ValueTask DisposeAsync()
    {
        _tcp.Dispose();

        return ValueTask.CompletedTask;
    }

    private async Task WriteText(string text) => await _stream.WriteAsync(Encoding.ASCII.GetBytes(text), Ct);
}
