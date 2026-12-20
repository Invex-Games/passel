using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>
///     Google, as far as the API sees it: an OpenID Connect discovery document and its signing keys, served over http
///     on the loopback address, which only Development accepts. The keys are made for this test run. The API under
///     test fetches them as it fetches Google's, so its key download and cache are tested too.
/// </summary>
internal static class FakeGoogle
{
    /// <summary>Google's issuer, as tokens name it; the API also accepts it without the scheme.</summary>
    public const string Issuer = "https://accounts.google.com";

    /// <summary>The client ids the test API accepts as audiences: web, extension and Android.</summary>
    public static readonly string[] ClientIds = ["web.test.apps", "extension.test.apps", "android.test.apps"];

    private const string KeyId = "fake-google-1";

    private static readonly Lazy<Task<string>> Started = new(Start);

    /// <summary>The key Google signs with.</summary>
    public static readonly RsaSecurityKey SigningKey = new(RSA.Create(2048)) { KeyId = KeyId };

    /// <summary>Another key with the same id, as a forger would sign with.</summary>
    public static readonly RsaSecurityKey ForgedKey = new(RSA.Create(2048)) { KeyId = KeyId };

    /// <summary>Where the discovery document is, once started.</summary>
    public static Task<string> MetadataAddress() => Started.Value;

    /// <summary>A Google subject no other test uses.</summary>
    public static string NewSubject() => RandomNumberGenerator.GetInt32(1, int.MaxValue).ToString("D10") +
                                        RandomNumberGenerator.GetInt32(1, int.MaxValue).ToString("D11");

    /// <summary>
    ///     An ID token, good unless the arguments say otherwise. <paramref name="emailVerified" /> is written as is
    ///     (a boolean, a string, or left out when null).
    /// </summary>
    public static string IdToken(
        string subject,
        string? nonce,
        string? audience = null,
        string issuer = Issuer,
        DateTime? expires = null,
        string? name = "Test User",
        SecurityKey? key = null,
        string? email = "someone@example.com",
        object? emailVerified = null)
    {
        var now = DateTime.UtcNow;
        var claims = new Dictionary<string, object> { ["sub"] = subject };

        if (email is not null)
            claims["email"] = email;

        if (emailVerified is not null)
            claims["email_verified"] = emailVerified;

        if (nonce is not null)
            claims["nonce"] = nonce;

        if (name is not null)
            claims["name"] = name;

        var expiresAt = expires ?? now.AddHours(1);

        return new JsonWebTokenHandler { SetDefaultTimesOnTokenCreation = false }.CreateToken(new SecurityTokenDescriptor
        {
            Issuer = issuer,
            Audience = audience ?? ClientIds[0],
            Claims = claims,
            IssuedAt = expiresAt.AddHours(-1),
            NotBefore = expiresAt.AddHours(-1),
            Expires = expiresAt,
            SigningCredentials = new(key ?? SigningKey, SecurityAlgorithms.RsaSha256),
        });
    }

    private static async Task<string> Start()
    {
        var builder = WebApplication.CreateBuilder(new WebApplicationOptions { EnvironmentName = "Production" });
        builder.WebHost.UseUrls("http://127.0.0.1:0");
        builder.Logging.ClearProviders();

        // The tests' directory holds the API's appsettings.json, whose AllowedHosts would refuse 127.0.0.1
        builder.Configuration["AllowedHosts"] = "*";

        var app = builder.Build();
        var jwk = JsonWebKeyConverter.ConvertFromRSASecurityKey(new(SigningKey.Rsa.ExportParameters(false)) { KeyId = KeyId });

        app.MapGet("/.well-known/openid-configuration", (HttpContext context) => Results.Text(JsonSerializer.Serialize(
            new Dictionary<string, object>
            {
                ["issuer"] = Issuer,
                ["jwks_uri"] = $"{context.Request.Scheme}://{context.Request.Host}/certs",
                ["id_token_signing_alg_values_supported"] = new[] { "RS256" },
            }), "application/json"));

        var keys = JsonSerializer.Serialize(new Dictionary<string, object>
        {
            ["keys"] = new[]
            {
                new Dictionary<string, string>
                {
                    ["kty"] = "RSA", ["alg"] = "RS256", ["use"] = "sig", ["kid"] = KeyId, ["n"] = jwk.N, ["e"] = jwk.E,
                },
            },
        });

        app.MapGet("/certs", () => Results.Text(keys, "application/json"));

        await app.StartAsync();

        // The port Kestrel chose: the configured URL still says 0
        var address = app.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!
            .Addresses.First();

        return address + "/.well-known/openid-configuration";
    }
}
