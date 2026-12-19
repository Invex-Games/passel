using System.Net;
using System.Net.Sockets;
using System.Threading.RateLimiting;
using Microsoft.Extensions.Options;

namespace Passel.Api.ClientErrors;

/// <summary>The client error endpoint's settings, in the <c>ClientErrors</c> section.</summary>
public sealed class ClientErrorOptions
{
    public const string SectionName = "ClientErrors";

    /// <summary>Reports one client address may send a minute.</summary>
    public int PerAddressPerMinute { get; set; } = 10;

    /// <summary>Reports the endpoint takes a minute, from every address together.</summary>
    public int PerMinute { get; set; } = 60;

    /// <summary>
    ///     Whether the client's address is the last <c>X-Forwarded-For</c> hop rather than the connection's. True in
    ///     production, where the API publishes no port and only the server's Caddy reaches it: Caddy replaces the header
    ///     it got, or appends to one from a proxy it trusts, so the last hop is the address Caddy saw.
    /// </summary>
    public bool TrustForwardedFor { get; set; }
}

/// <summary>
///     The endpoint's two limits: per client address, then for every address together. The address is checked first, so
///     one noisy client uses up its own allowance before it touches the shared one. Addresses are only keys in memory,
///     forgotten once idle, and never logged.
/// </summary>
public sealed class ClientErrorLimiter : IAsyncDisposable
{
    private static readonly TimeSpan Window = TimeSpan.FromMinutes(1);

    private readonly PartitionedRateLimiter<HttpContext> _global;
    private readonly PartitionedRateLimiter<HttpContext> _limiter;
    private readonly PartitionedRateLimiter<HttpContext> _perAddress;
    private readonly bool _trustForwardedFor;

    public ClientErrorLimiter(IOptions<ClientErrorOptions> options)
    {
        var settings = options.Value;
        _trustForwardedFor = settings.TrustForwardedFor;

        _perAddress = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            RateLimitPartition.GetFixedWindowLimiter(Address(context), _ => Limit(settings.PerAddressPerMinute)));

        _global = PartitionedRateLimiter.Create<HttpContext, string>(_ =>
            RateLimitPartition.GetFixedWindowLimiter("all", _ => Limit(settings.PerMinute)));

        _limiter = PartitionedRateLimiter.CreateChained(_perAddress, _global);
    }

    /// <summary>Takes one report's permit, or says how long until there is one.</summary>
    public bool TryAcquire(HttpContext context, out TimeSpan retryAfter)
    {
        using var lease = _limiter.AttemptAcquire(context);

        retryAfter = lease.TryGetMetadata(MetadataName.RetryAfter, out var after) ? after : Window;

        return lease.IsAcquired;
    }

    /// <summary>The chained limiter doesn't own the two it chains, so each is disposed too, with its timer.</summary>
    public async ValueTask DisposeAsync()
    {
        await _limiter.DisposeAsync();
        await _perAddress.DisposeAsync();
        await _global.DisposeAsync();
    }

    /// <summary>
    ///     The key for the client's address: the address itself for IPv4, its /64 for IPv6, which is what one
    ///     household or device usually gets.
    /// </summary>
    internal string Address(HttpContext context)
    {
        var address = (_trustForwardedFor ? LastForwardedFor(context.Request.Headers["X-Forwarded-For"].ToArray()) : null) ??
                      context.Connection.RemoteIpAddress;

        if (address is null)
            return "unknown";

        if (address.IsIPv4MappedToIPv6)
            address = address.MapToIPv4();

        if (address.AddressFamily != AddressFamily.InterNetworkV6)
            return address.ToString();

        var bytes = address.GetAddressBytes();
        Array.Clear(bytes, 8, 8);

        return new IPAddress(bytes) + "/64";
    }

    /// <summary>The last hop of the last <c>X-Forwarded-For</c> header, or null when there is none or it isn't an address.</summary>
    internal static IPAddress? LastForwardedFor(string?[] values)
    {
        if (values is not [.., { } last])
            return null;

        var hop = last[(last.LastIndexOf(',') + 1)..].Trim();

        return IPAddress.TryParse(hop, out var address) ? address : null;
    }

    private static FixedWindowRateLimiterOptions Limit(int permits) => new()
    {
        PermitLimit = permits,
        Window = Window,
        QueueLimit = 0,
        AutoReplenishment = true,
    };
}
