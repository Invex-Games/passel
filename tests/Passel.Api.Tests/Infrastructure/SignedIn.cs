using System.Net.Http.Json;
using System.Security.Cryptography;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>One installation, signed in with Google through <see cref="FakeGoogle" />: its tokens, and a client that uses them.</summary>
internal sealed class SignedIn(string accessToken, string refreshToken, string userId, HttpClient client) : IDisposable
{
    public string AccessToken { get; } = accessToken;

    public string RefreshToken { get; } = refreshToken;

    /// <summary>The user's public id.</summary>
    public string UserId { get; } = userId;

    /// <summary>A client that sends the access token as Bearer.</summary>
    public HttpClient Client { get; } = client;

    /// <summary>Signs in a new installation of the Google user <paramref name="subject" />, on a Development API.</summary>
    public static async Task<SignedIn> As(ApiFactory api, string subject)
    {
        using var anonymous = api.CreateClient(null);
        var nonce = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));

        using var response = await anonymous.PostAsJsonAsync("/api/auth/google",
            new { idToken = FakeGoogle.IdToken(subject, nonce), nonce }, TestContext.Current.CancellationToken);

        response.EnsureSuccessStatusCode();
        var tokens = await response.ReadJson();
        var accessToken = tokens.GetProperty("accessToken").GetString()!;

        return new(accessToken,
            tokens.GetProperty("refreshToken").GetString()!,
            tokens.GetProperty("user").GetProperty("id").GetString()!,
            api.CreateBearerClient(accessToken));
    }

    public void Dispose() => Client.Dispose();
}
