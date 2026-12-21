using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Passel.Api.Push;

/// <summary>The <c>Push:Fcm</c> configuration section (decisions 0012 and 0018).</summary>
public sealed class FcmOptions
{
    public const string SectionName = "Push:Fcm";

    /// <summary>
    ///     The service account's JSON key, base64-encoded (<c>base64 -w0 key.json</c>), or the JSON itself. Unset or
    ///     empty, push is off and the API runs without it. A secret: the server's <c>.env</c> has it as
    ///     <c>PASSEL_FCM_SERVICE_ACCOUNT_KEY</c>, and it never goes through CI.
    /// </summary>
    public string? ServiceAccountKey { get; set; }

    /// <summary>FCM's HTTP v1 origin. Only tests change it.</summary>
    public Uri Endpoint { get; set; } = new("https://fcm.googleapis.com");
}

/// <summary>What Passel reads from a service account's JSON key.</summary>
public sealed class ServiceAccountKey
{
    [JsonPropertyName("type")] public string? Type { get; init; }

    [JsonPropertyName("project_id")] public string? ProjectId { get; init; }

    [JsonPropertyName("private_key_id")] public string? PrivateKeyId { get; init; }

    [JsonPropertyName("private_key")] public string? PrivateKey { get; init; }

    [JsonPropertyName("client_email")] public string? ClientEmail { get; init; }

    [JsonPropertyName("token_uri")] public string? TokenUri { get; init; }

    /// <summary>
    ///     Reads the configured key: base64 of the JSON, or the JSON. Throws with a message that names the setting, and
    ///     never quotes the key, when it can't be read.
    /// </summary>
    public static (ServiceAccountKey Key, RSA PrivateKey) Parse(string configured)
    {
        var text = configured.Trim();

        if (!text.StartsWith('{'))
        {
            try
            {
                text = Encoding.UTF8.GetString(Convert.FromBase64String(text));
            }
            catch (FormatException)
            {
                throw Invalid("is neither JSON nor base64");
            }
        }

        ServiceAccountKey? key;

        try
        {
            key = JsonSerializer.Deserialize<ServiceAccountKey>(text);
        }
        catch (JsonException)
        {
            throw Invalid("is not a service account's JSON key");
        }

        if (key is not { Type: "service_account", ProjectId.Length: > 0, ClientEmail.Length: > 0, PrivateKey.Length: > 0 })
            throw Invalid("is not a service account's JSON key: it needs type, project_id, client_email and private_key");

        if (!Uri.TryCreate(key.TokenUri ?? "https://oauth2.googleapis.com/token", UriKind.Absolute, out _))
            throw Invalid("has a token_uri that is not an absolute URL");

        var rsa = RSA.Create();

        try
        {
            rsa.ImportFromPem(key.PrivateKey);
        }
        catch (Exception ex) when (ex is ArgumentException or CryptographicException)
        {
            rsa.Dispose();

            throw Invalid("has a private_key that is not an RSA key in PEM");
        }

        return (key, rsa);
    }

    private static InvalidOperationException Invalid(string why) =>
        new($"{FcmOptions.SectionName}:{nameof(FcmOptions.ServiceAccountKey)} {why} (docs/deploying.md)");
}
