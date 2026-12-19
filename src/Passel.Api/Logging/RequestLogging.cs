using System.Diagnostics;
using Microsoft.AspNetCore.Diagnostics;

namespace Passel.Api.Logging;

/// <summary>
///     One log line per request, for the 5xx alert (docs/monitoring.md): the method, the route's template, the status
///     and how long it took. Never the path as sent, the query string, a header, the body, the user or the client's
///     address (decision 0010). ASP.NET Core's own request lines would carry the full URL, so they stay off.
/// </summary>
public static partial class RequestLogging
{
    /// <summary>The category, which the monitoring stack's rules match on.</summary>
    public const string Category = "Passel.Api.Requests";

    /// <summary>What a request that matched no endpoint logs as its route: its path could hold anything.</summary>
    public const string Unmatched = "(unmatched)";

    private const string HealthRoute = "/api/health";

    /// <summary>
    ///     Adds the request log. It goes first, outside the exception handler, so it logs the status a client really got,
    ///     500 included.
    /// </summary>
    public static IApplicationBuilder UseRequestLogging(this IApplicationBuilder app)
    {
        var logger = app.ApplicationServices.GetRequiredService<ILoggerFactory>().CreateLogger(Category);

        return app.Use(async (context, next) =>
        {
            var started = Stopwatch.GetTimestamp();
            var threw = false;

            try
            {
                await next(context);
            }
            catch
            {
                threw = true;
                throw;
            }
            finally
            {
                Log(logger, context, Stopwatch.GetElapsedTime(started), threw);
            }
        });
    }

    private static void Log(ILogger logger, HttpContext context, TimeSpan elapsed, bool threw)
    {
        var route = Route(context);

        // The container's health check asks every 15 seconds; a failing check logs its own warning
        if (route == HealthRoute || !logger.IsEnabled(LogLevel.Information))
            return;

        // An exception that got past the exception handler before the response started becomes Kestrel's 500
        var status = threw && !context.Response.HasStarted
            ? StatusCodes.Status500InternalServerError
            : context.Response.StatusCode;

        LogRequest(logger, Method(context.Request.Method), route, status, (long)elapsed.TotalMilliseconds,
            context.RequestAborted.IsCancellationRequested);
    }

    /// <summary>
    ///     The matched endpoint's route template. After an unhandled exception the handler has cleared the endpoint, and
    ///     its feature keeps the one that threw.
    /// </summary>
    internal static string Route(HttpContext context)
    {
        var endpoint = context.GetEndpoint() ?? context.Features.Get<IExceptionHandlerFeature>()?.Endpoint;

        return endpoint is RouteEndpoint { RoutePattern.RawText: { Length: > 0 } template } ? template : Unmatched;
    }

    /// <summary>The standard methods as they are; anything else, which a client chose freely, as OTHER.</summary>
    internal static string Method(string method) => method switch
    {
        _ when HttpMethods.IsGet(method) => HttpMethods.Get,
        _ when HttpMethods.IsPost(method) => HttpMethods.Post,
        _ when HttpMethods.IsPut(method) => HttpMethods.Put,
        _ when HttpMethods.IsPatch(method) => HttpMethods.Patch,
        _ when HttpMethods.IsDelete(method) => HttpMethods.Delete,
        _ when HttpMethods.IsHead(method) => HttpMethods.Head,
        _ when HttpMethods.IsOptions(method) => HttpMethods.Options,
        _ => "OTHER",
    };

    [LoggerMessage(LogLevel.Information,
        "{Method} {Route} responded {StatusCode} in {DurationMs} ms (aborted: {Aborted})")]
    private static partial void LogRequest(
        ILogger logger,
        string method,
        string route,
        int statusCode,
        long durationMs,
        bool aborted);
}
