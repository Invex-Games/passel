using System.Net;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;

namespace Atom.Helpers;

/// <summary>
///     The post-deploy smoke test (docs/deploying.md): the site answers over HTTPS with a certificate that validates and
///     isn't about to expire, sends HSTS, marks its pages no-cache, the API is healthy and is the expected version, the
///     privacy and terms pages are their prerendered pages rather than the app shell, the development sign-in is
///     refused, and the anonymous refresh endpoint answers an unknown token with an uncached 401.
/// </summary>
internal interface ISmokeTestHelper : IBuildAccessor
{
    /// <summary>
    ///     The fewest days a publicly trusted certificate may have left. Caddy renews a month before expiry.
    /// </summary>
    private const int MinimumCertificateDays = 7;

    /// <summary>How long the API gets to answer healthy after a deploy or rollback.</summary>
    private static readonly TimeSpan HealthWait = TimeSpan.FromSeconds(90);

    /// <summary>
    ///     Runs every check against <paramref name="baseUrl" /> and throws <see cref="StepFailedException" /> naming each
    ///     one that failed.
    /// </summary>
    /// <param name="baseUrl">The site, https://passel.link in production.</param>
    /// <param name="expectedVersion">The version /api/health must report, or null to accept any.</param>
    /// <param name="connectTo">
    ///     host:port to connect to instead of the URL's own host, keeping its name for SNI and Host (curl's
    ///     <c>--connect-to</c>): for a local Caddy answering as passel.link.
    /// </param>
    /// <param name="caCertificate">A PEM file of a root to trust besides the system's: a local Caddy's own CA.</param>
    async Task RunSmokeTest(
        string baseUrl,
        string? expectedVersion,
        string? connectTo,
        string? caCertificate,
        CancellationToken cancellationToken)
    {
        var site = new Uri(baseUrl.TrimEnd('/') + "/");

        if (site.Scheme != Uri.UriSchemeHttps)
            throw new StepFailedException($"The smoke test checks TLS, so {baseUrl} must be https");

        X509Certificate2? serverCertificate = null;
        using var http = CreateClient(connectTo, caCertificate, certificate => serverCertificate ??= certificate);
        var failures = new List<string>();

        // The API first, with retries: it may still be starting
        var health = await WaitForHealth(http, new(site, "api/health"), expectedVersion, cancellationToken);

        if (health is not null)
            failures.Add(health);
        else
            Logger.LogInformation("Smoke test: /api/health is healthy{Version}",
                expectedVersion is null ? "" : $" at {expectedVersion}");

        if (serverCertificate is null)
        {
            failures.Add("no TLS certificate was seen");
        }
        else
        {
            var daysLeft = (serverCertificate.NotAfter.ToUniversalTime() - DateTime.UtcNow).TotalDays;

            // A local CA, such as a local Caddy's, issues certificates for hours, not months
            var minimumDays = string.IsNullOrWhiteSpace(caCertificate) ? MinimumCertificateDays : 0;

            if (daysLeft < minimumDays)
                failures.Add($"the TLS certificate expires in {daysLeft:0.0} days ({serverCertificate.NotAfter:u})");
            else
                Logger.LogInformation("Smoke test: the TLS certificate validates and has {Days:0} days left", daysLeft);
        }

        failures.AddRange(await CheckPage(http, site, "", null, cancellationToken));
        failures.AddRange(await CheckPage(http, site, "privacy", "<title>Privacy policy", cancellationToken));
        failures.AddRange(await CheckPage(http, site, "terms", "<title>Terms of use", cancellationToken));
        failures.AddRange(await CheckDevSignInRefused(http, site, cancellationToken));
        failures.AddRange(await CheckRefreshRefused(http, site, cancellationToken));

        if (failures.Count > 0)
            throw new StepFailedException($"The smoke test failed against {site}: {string.Join("; ", failures)}");

        Logger.LogInformation("Smoke test passed against {Site}", site);
    }

    private static HttpClient CreateClient(
        string? connectTo,
        string? caCertificate,
        Action<X509Certificate2> onCertificate)
    {
        X509Certificate2Collection? trust = null;

        if (!string.IsNullOrWhiteSpace(caCertificate))
        {
            trust = [];
            trust.ImportFromPemFile(caCertificate);
        }

        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseProxy = false,
            ConnectTimeout = TimeSpan.FromSeconds(15),
            SslOptions = new()
            {
                RemoteCertificateValidationCallback = (_, certificate, chain, errors) =>
                {
                    if (certificate is null)
                        return false;

                    var leaf = new X509Certificate2(certificate);
                    onCertificate(leaf);

                    if (trust is null)
                        return errors == SslPolicyErrors.None;

                    // A local CA: the name must still match, and the chain must end at that CA
                    if ((errors & ~SslPolicyErrors.RemoteCertificateChainErrors) != SslPolicyErrors.None)
                        return false;

                    using var custom = new X509Chain();
                    custom.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
                    custom.ChainPolicy.CustomTrustStore.AddRange(trust);
                    custom.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;

                    if (chain is not null)
                        foreach (var element in chain.ChainElements)
                            custom.ChainPolicy.ExtraStore.Add(element.Certificate);

                    return custom.Build(leaf);
                },
            },
        };

        if (!string.IsNullOrWhiteSpace(connectTo))
        {
            var separator = connectTo.LastIndexOf(':');

            if (separator <= 0 || !int.TryParse(connectTo[(separator + 1)..], out var port))
                throw new StepFailedException($"smoke-connect-to must be host:port, not {connectTo}");

            var host = connectTo[..separator];

            handler.ConnectCallback = async (_, token) =>
            {
                var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };

                try
                {
                    await socket.ConnectAsync(host, port, token);

                    return new NetworkStream(socket, true);
                }
                catch
                {
                    socket.Dispose();

                    throw;
                }
            };
        }

        return new(handler)
        {
            Timeout = TimeSpan.FromSeconds(20),
            DefaultRequestHeaders = { UserAgent = { new ProductInfoHeaderValue("passel-smoke-test", "1") } },
        };
    }

    /// <summary>Null once /api/health answers healthy (at the expected version), else why not.</summary>
    private async Task<string?> WaitForHealth(
        HttpClient http,
        Uri url,
        string? expectedVersion,
        CancellationToken cancellationToken)
    {
        var deadline = DateTime.UtcNow + HealthWait;
        string problem;

        while (true)
        {
            try
            {
                using var response = await http.GetAsync(url, cancellationToken);
                var body = await response.Content.ReadAsStringAsync(cancellationToken);

                if (response.StatusCode != HttpStatusCode.OK)
                {
                    problem = $"/api/health answered {(int)response.StatusCode}";
                }
                else
                {
                    using var json = JsonDocument.Parse(body);
                    var status = json.RootElement.GetProperty("status").GetString();
                    var version = json.RootElement.GetProperty("version").GetString();

                    if (status != "healthy")
                        problem = $"/api/health says {status}";
                    else if (expectedVersion is not null && version != expectedVersion)
                        problem = $"/api/health reports version {version}, not {expectedVersion}";
                    else
                        return null;
                }
            }
            catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException
                                           or KeyNotFoundException or InvalidOperationException &&
                                       !cancellationToken.IsCancellationRequested)
            {
                problem = $"/api/health failed: {ex.Message}";
            }

            if (DateTime.UtcNow >= deadline)
                return problem;

            Logger.LogInformation("Smoke test: {Problem}; trying again", problem);
            await Task.Delay(TimeSpan.FromSeconds(5), cancellationToken);
        }
    }

    /// <summary>
    ///     A page answers 200 with HTML, HSTS and no-cache, and holds <paramref name="marker" />: a prerendered page's
    ///     own title, which the app shell that unknown paths fall back to doesn't have.
    /// </summary>
    private async Task<IEnumerable<string>> CheckPage(
        HttpClient http,
        Uri site,
        string path,
        string? marker,
        CancellationToken cancellationToken)
    {
        var name = "/" + path;

        try
        {
            using var response = await http.GetAsync(new Uri(site, path), cancellationToken);

            if (response.StatusCode != HttpStatusCode.OK)
                return [$"{name} answered {(int)response.StatusCode}"];

            var problems = new List<string>();

            if (response.Content.Headers.ContentType?.MediaType != "text/html")
                problems.Add($"{name} is {response.Content.Headers.ContentType?.MediaType}, not text/html");

            if (!response.Headers.TryGetValues("Strict-Transport-Security", out var hsts) ||
                !hsts.Any(value => value.Contains("max-age=", StringComparison.OrdinalIgnoreCase)))
                problems.Add($"{name} has no Strict-Transport-Security header");

            // A page is revalidated on every load, so a deploy or a rollback shows at once (deploy/images/web/Caddyfile)
            if (response.Headers.CacheControl is not { NoCache: true })
                problems.Add($"{name} is not sent with Cache-Control: no-cache");

            if (marker is not null &&
                !(await response.Content.ReadAsStringAsync(cancellationToken)).Contains(marker, StringComparison.Ordinal))
                problems.Add($"{name} is not its prerendered page (no \"{marker}\")");

            if (problems.Count == 0)
                Logger.LogInformation("Smoke test: {Page} is served", name);

            return problems;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException &&
                                   !cancellationToken.IsCancellationRequested)
        {
            return [$"{name} failed: {ex.Message}"];
        }
    }

    /// <summary>The development scheme refuses every request outside Development; production must answer 401.</summary>
    private async Task<IEnumerable<string>> CheckDevSignInRefused(
        HttpClient http,
        Uri site,
        CancellationToken cancellationToken)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(site, "api/me"));
            request.Headers.Authorization = new("Dev", "smoke-test");
            using var response = await http.SendAsync(request, cancellationToken);

            if (response.StatusCode != HttpStatusCode.Unauthorized)
                return [$"/api/me with the development sign-in answered {(int)response.StatusCode}, not 401"];

            Logger.LogInformation("Smoke test: the development sign-in is refused");

            return [];
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException &&
                                   !cancellationToken.IsCancellationRequested)
        {
            return [$"/api/me failed: {ex.Message}"];
        }
    }

    /// <summary>
    ///     The anonymous auth endpoints are reached and answer as the contract says, without a Google token: a refresh
    ///     with a token that isn't one is refused with a problem, 401, never cached. The token doesn't parse, so the
    ///     API refuses it before it touches the database. It uses one of the address's 30 refreshes a minute, so a 429 with
    ///     Retry-After passes too, with a warning: the endpoint answered as the contract says, and the runner's address,
    ///     which other jobs may share, ran out of allowance. Failing on it would roll a healthy release back.
    /// </summary>
    private async Task<IEnumerable<string>> CheckRefreshRefused(
        HttpClient http,
        Uri site,
        CancellationToken cancellationToken)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(site, "api/auth/refresh"))
            {
                Content = new StringContent("""{"refreshToken":"smoke-test"}""", System.Text.Encoding.UTF8,
                    "application/json"),
            };

            using var response = await http.SendAsync(request, cancellationToken);
            var problems = new List<string>();
            var limited = response.StatusCode == HttpStatusCode.TooManyRequests;

            if (limited && response.Headers.RetryAfter is null)
                problems.Add("/api/auth/refresh answered 429 without Retry-After");
            else if (!limited && response.StatusCode != HttpStatusCode.Unauthorized)
                problems.Add($"/api/auth/refresh with an unknown token answered {(int)response.StatusCode}, not 401");

            if (response.Content.Headers.ContentType?.MediaType != "application/problem+json")
                problems.Add(
                    $"/api/auth/refresh answered {response.Content.Headers.ContentType?.MediaType}, not application/problem+json");

            if (response.Headers.CacheControl is not { NoStore: true })
                problems.Add("/api/auth/refresh is not sent with Cache-Control: no-store");

            if (problems.Count == 0 && limited)
                Logger.LogWarning("Smoke test: the refresh endpoint answered 429, the rate limit for this address");
            else if (problems.Count == 0)
                Logger.LogInformation("Smoke test: the refresh endpoint refuses an unknown token");

            return problems;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException &&
                                   !cancellationToken.IsCancellationRequested)
        {
            return [$"/api/auth/refresh failed: {ex.Message}"];
        }
    }
}
