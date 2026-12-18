using System.Reflection;
using Npgsql;

namespace Passel.Api.Health;

/// <summary>
///     <c>GET /api/health</c>: whether the API can reach PostgreSQL, and which version it is. Anonymous and in every
///     environment, for the container's health check and the deploy's smoke test.
/// </summary>
public static partial class HealthEndpoints
{
    /// <summary>How long the database gets to answer, well inside the container probe's own 5 seconds.</summary>
    private static readonly TimeSpan DatabaseTimeout = TimeSpan.FromSeconds(3);

    /// <summary>The API's version, as the deploy built it (<c>-p:Version=...</c>), without the commit metadata.</summary>
    internal static readonly string Version = ReadVersion();

    public static void MapHealthEndpoints(this IEndpointRouteBuilder app) =>
        app.MapGet("/api/health", GetHealth).WithName("getHealth").WithTags("Health").AllowAnonymous();

    private static async Task<IResult> GetHealth(
        HttpContext context,
        NpgsqlDataSource dataSource,
        ILoggerFactory loggerFactory,
        CancellationToken cancellationToken)
    {
        context.Response.Headers.CacheControl = "no-store";

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(DatabaseTimeout);

        try
        {
            await using var command = dataSource.CreateCommand("select 1");
            await command.ExecuteScalarAsync(timeout.Token);
        }
        catch (Exception ex) when (!cancellationToken.IsCancellationRequested)
        {
            // One line, no stack: the event listener already reports a lost database in full
            LogUnhealthy(loggerFactory.CreateLogger(typeof(HealthEndpoints).FullName!), ex.GetType().Name, ex.Message);

            return TypedResults.Json(new HealthResponse("unhealthy", Version),
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        return TypedResults.Ok(new HealthResponse("healthy", Version));
    }

    private static string ReadVersion()
    {
        var version = typeof(HealthEndpoints).Assembly
            .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?
            .InformationalVersion;

        // The SDK appends "+<commit>" when it knows the source revision
        var plus = version?.IndexOf('+') ?? -1;

        if (plus >= 0)
            version = version![..plus];

        return string.IsNullOrEmpty(version) ? "unknown" : version;
    }

    [LoggerMessage(LogLevel.Warning, "Health check: the database didn't answer ({Error}: {Message})")]
    private static partial void LogUnhealthy(ILogger logger, string error, string message);

    internal sealed record HealthResponse(string Status, string Version);
}
