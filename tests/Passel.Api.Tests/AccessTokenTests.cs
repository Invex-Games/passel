using Microsoft.IdentityModel.JsonWebTokens;
using Passel.Api.Auth;

namespace Passel.Api.Tests;

/// <summary>
///     Access tokens' lifetimes: <c>exp</c> is in whole seconds, and a token must live at least the
///     <c>expiresIn</c> it is issued with, which is its lifetime in whole seconds.
/// </summary>
public sealed class AccessTokenTests
{
    private static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(15);

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(700)]
    [InlineData(999)]
    public void A_token_lives_at_least_its_lifetime_and_less_than_a_second_more(int milliseconds)
    {
        var issuedAt = new DateTimeOffset(2026, 12, 21, 12, 0, 0, milliseconds, TimeSpan.Zero);
        var tokens = new AccessTokens(AccessTokens.RandomKey(), Lifetime, new FixedTime(issuedAt));

        var token = new JsonWebToken(tokens.Issue("u", Guid.NewGuid()));
        var lives = new DateTimeOffset(token.ValidTo, TimeSpan.Zero) - issuedAt;

        Assert.InRange(lives, Lifetime, Lifetime + TimeSpan.FromSeconds(1) - TimeSpan.FromTicks(1));    }

    [Fact]
    public void A_token_issued_on_a_whole_second_expires_exactly_its_lifetime_later()
    {
        var issuedAt = new DateTimeOffset(2026, 12, 21, 12, 0, 0, TimeSpan.Zero);
        var tokens = new AccessTokens(AccessTokens.RandomKey(), Lifetime, new FixedTime(issuedAt));

        var token = new JsonWebToken(tokens.Issue("u", Guid.NewGuid()));

        Assert.Equal(issuedAt + Lifetime, new DateTimeOffset(token.ValidTo, TimeSpan.Zero));
    }

    private sealed class FixedTime(DateTimeOffset now) : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => now;
    }
}
