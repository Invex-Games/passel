using Atom.Helpers;

namespace Passel.Build.Tests;

/// <summary>
///     <see cref="RegistryRetry" />: a push that ends in a passing fault is tried again, with a growing wait, and one
///     that the registry refuses is not.
/// </summary>
public class RegistryRetryTests
{
    // All that docker printed when two Build runs' pushes to ghcr.io failed on 22 December 2026
    private const string UnknownBlob = "unknown blob";

    [Fact]
    public void Waits_twice_as_long_after_each_try_and_then_gives_up()
    {
        var waits = Enumerable.Range(1, RegistryRetry.MaxTries).Select(tried => RegistryRetry.WaitAfter(tried, UnknownBlob));

        Assert.Equal(
            [
                TimeSpan.FromSeconds(15),
                TimeSpan.FromSeconds(30),
                TimeSpan.FromSeconds(60),
                TimeSpan.FromSeconds(120),
                null,
            ],
            waits);
    }

    [Fact]
    public void Gives_up_after_more_tries_than_the_most() =>
        Assert.Null(RegistryRetry.WaitAfter(RegistryRetry.MaxTries + 1, UnknownBlob));

    [Fact]
    public void Rejects_a_try_before_the_first() =>
        Assert.Throws<ArgumentOutOfRangeException>(() => RegistryRetry.WaitAfter(0, UnknownBlob));

    [Theory]
    [InlineData(UnknownBlob)]
    [InlineData("")]
    [InlineData("none, only exit code 1")]
    [InlineData("error from registry: unknown blob")]
    [InlineData("received unexpected HTTP status: 503 Service Unavailable")]
    [InlineData("Error response from daemon: login attempt to https://ghcr.io/v2/ failed with status: 503 Service Unavailable")]
    [InlineData("Error response from daemon: Get \"https://ghcr.io/v2/\": context deadline exceeded (Client.Timeout exceeded while awaiting headers)")]
    [InlineData("toomanyrequests: retry-after: 412.401µs, allowed: 44000/minute")]
    [InlineData("net/http: TLS handshake timeout")]
    [InlineData("dial tcp: lookup ghcr.io: no such host")]
    [InlineData("dial tcp 127.0.0.1:5000: connect: connection refused")]
    // 401 and 403 as numbers say nothing on their own
    [InlineData("unknown blob sha256:4014034014034014034014034014034014034014034014034014034014034014")]
    public void Tries_again_after_a_fault_that_may_pass(string answer)
    {
        Assert.False(RegistryRetry.IsRefusal(answer));
        Assert.NotNull(RegistryRetry.WaitAfter(1, answer));
    }

    [Theory]
    [InlineData("denied: permission_denied: write_package")]
    [InlineData("error from registry: permission_denied: write_package")]
    [InlineData("denied: requested access to the resource is denied")]
    [InlineData("unauthorized: authentication required")]
    [InlineData("UNAUTHORIZED: unauthenticated: User cannot be authenticated with the token provided.")]
    [InlineData("Error response from daemon: login attempt to https://ghcr.io/v2/ failed with status: 401 Unauthorized")]
    [InlineData("Error response from daemon: login attempt to https://ghcr.io/v2/ failed with status: 403 Forbidden")]
    [InlineData("no basic auth credentials")]
    public void Gives_up_at_once_when_the_registry_refuses(string answer)
    {
        Assert.True(RegistryRetry.IsRefusal(answer));
        Assert.Null(RegistryRetry.WaitAfter(1, answer));
    }
}
