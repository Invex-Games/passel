using System.Net;
using System.Net.Sockets;
using Microsoft.Extensions.Options;

namespace Passel.Api.Limits;

/// <summary>How the API tells where a request came from, in the <c>ClientAddress</c> section.</summary>
public sealed class ClientAddressOptions
{
    public const string SectionName = "ClientAddress";

    /// <summary>
    ///     Whether the client's address is the last <c>X-Forwarded-For</c> hop rather than the connection's. True in
    ///     production, where the API publishes no port and only the server's Caddy reaches it: Caddy replaces the header
    ///     it got, or appends to one from a proxy it trusts, so the last hop is the address Caddy saw. False in
    ///     Development, where anything may connect, so a client can't pick its own address.
    /// </summary>
    public bool TrustForwardedFor { get; set; }
}

/// <summary>
///     The key the per-address limits count a request under: the address itself for IPv4, its /64 for IPv6, which is
///     what one household or device usually gets. Keys live only in the limiters' memory, forgotten once idle, and are
///     never logged or stored.
/// </summary>
public sealed class ClientAddress(IOptions<ClientAddressOptions> options)
{
    private readonly bool _trustForwardedFor = options.Value.TrustForwardedFor;

    /// <summary>The request's key.</summary>
    public string Key(HttpContext context)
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

    /// <summary>
    ///     The last hop of the last <c>X-Forwarded-For</c> header, or null when there is none or it isn't an address.
    ///     Only the last hop: the ones before it are whatever the client sent, and anyone can write those.
    /// </summary>
    internal static IPAddress? LastForwardedFor(string?[] values)
    {
        if (values is not [.., { } last])
            return null;

        var hop = last[(last.LastIndexOf(',') + 1)..].Trim();

        return IPAddress.TryParse(hop, out var address) ? address : null;
    }
}
