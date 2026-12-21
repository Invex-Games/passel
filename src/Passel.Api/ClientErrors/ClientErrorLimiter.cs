using System.Threading.RateLimiting;
using Microsoft.Extensions.Options;
using Passel.Api.Limits;

namespace Passel.Api.ClientErrors;

/// <summary>The client error endpoint's settings, in the <c>ClientErrors</c> section.</summary>
public sealed class ClientErrorOptions
{
    public const string SectionName = "ClientErrors";

    /// <summary>Reports one client address may send a minute.</summary>
    public int PerAddressPerMinute { get; set; } = 10;

    /// <summary>Reports the endpoint takes a minute, from every address together.</summary>
    public int PerMinute { get; set; } = 60;
}

/// <summary>
///     The endpoint's two limits: per client address (<see cref="ClientAddress" />), then for every address together.
///     The address is checked first, so one noisy client uses up its own allowance before it touches the shared one.
/// </summary>
public sealed class ClientErrorLimiter : IAsyncDisposable
{
    private static readonly TimeSpan Window = TimeSpan.FromMinutes(1);

    private readonly PartitionedRateLimiter<HttpContext> _global;
    private readonly PartitionedRateLimiter<HttpContext> _limiter;
    private readonly PartitionedRateLimiter<HttpContext> _perAddress;

    public ClientErrorLimiter(IOptions<ClientErrorOptions> options, ClientAddress address)
    {
        var settings = options.Value;

        _perAddress = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            RateLimitPartition.GetFixedWindowLimiter(address.Key(context), _ => Limit(settings.PerAddressPerMinute)));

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

    private static FixedWindowRateLimiterOptions Limit(int permits) => new()
    {
        PermitLimit = permits,
        Window = Window,
        QueueLimit = 0,
        AutoReplenishment = true,
    };
}
