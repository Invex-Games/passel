using System.Collections;
using System.Globalization;
using System.Text.Json;
using Microsoft.Extensions.Options;
using Microsoft.Net.Http.Headers;
using JsonOptions = Microsoft.AspNetCore.Http.Json.JsonOptions;

namespace Passel.Api.ClientErrors;

/// <summary>
///     <c>POST /api/client-errors</c>: the clients' unhandled errors, logged at Error so that the monitoring stack's error
///     alert sees them as it sees the API's own (decision 0011). Anonymous, because an error on the sign-in page has no
///     session, and a report carries no sign-in details (the privacy policy). Rate limited per client address and in
///     all.
/// </summary>
public static class ClientErrorEndpoints
{
    /// <summary>The log category, which the monitoring stack's client error rule matches on.</summary>
    public const string Category = "Passel.Api.ClientErrors";

    /// <summary>The largest request body: 16 KB, room for the longest fields with every character escaped.</summary>
    public const int MaxRequestBodyBytes = 16 * 1024;

    private static readonly EventId ClientErrorEvent = new(1, "ClientError");

    public static void MapClientErrorEndpoints(this IEndpointRouteBuilder app) =>
        app.MapPost("/api/client-errors", ReportError)
            .WithName("reportClientError")
            .WithTags("Client errors")
            .AllowAnonymous();

    private static async Task<IResult> ReportError(
        HttpContext context,
        ClientErrorLimiter limiter,
        IOptions<JsonOptions> jsonOptions,
        ILoggerFactory loggerFactory,
        CancellationToken cancellationToken)
    {
        // Before the body is read, so a refused report costs nothing
        if (!limiter.TryAcquire(context, out var retryAfter))
        {
            context.Response.Headers.RetryAfter =
                Math.Max(1, (int)Math.Ceiling(retryAfter.TotalSeconds)).ToString(CultureInfo.InvariantCulture);

            return TypedResults.Problem(statusCode: StatusCodes.Status429TooManyRequests,
                title: "Too Many Requests",
                type: "https://tools.ietf.org/html/rfc6585#section-4",
                detail: "Too many error reports. Try again after Retry-After seconds.");
        }

        var (report, problem) = await ReadBody(context.Request, jsonOptions.Value.SerializerOptions, cancellationToken);

        if (problem is not null)
            return problem;

        var errors = ClientErrorValidation.Validate(report!);

        if (errors.Count > 0)
            return TypedResults.ValidationProblem(errors);

        Log(loggerFactory.CreateLogger(Category), report!);

        return TypedResults.NoContent();
    }

    /// <summary>
    ///     The report, at Error. The message line names only the client and its version; the error's message and stack
    ///     are values of their own, each written once, which keeps the JSON line within Docker's 16 KB.
    /// </summary>
    internal static void Log(ILogger logger, ClientErrorReport report)
    {
        if (!logger.IsEnabled(LogLevel.Error))
            return;

        var state = new ClientErrorLogState(report.Client!, report.AppVersion!, report.Message!, report.Stack);
        logger.Log(LogLevel.Error, ClientErrorEvent, state, null, static (s, _) => s.ToString());
    }

    /// <summary>
    ///     Reads a report's body by hand, as a send's is: 415 when it isn't JSON, 413 when it is over 16 KB, and 400 when
    ///     it can't be read. The JSON error isn't logged: it would name an unknown property.
    /// </summary>
    private static async Task<(ClientErrorReport? Report, IResult? Problem)> ReadBody(
        HttpRequest request,
        JsonSerializerOptions options,
        CancellationToken cancellationToken)
    {
        if (!MediaTypeHeaderValue.TryParse(request.ContentType, out var contentType) ||
            !contentType.MediaType.Equals("application/json", StringComparison.OrdinalIgnoreCase) ||
            (contentType.Charset.HasValue &&
             !HeaderUtilities.RemoveQuotes(contentType.Charset).Equals("utf-8", StringComparison.OrdinalIgnoreCase)))
            return (null, TypedResults.Problem(statusCode: StatusCodes.Status415UnsupportedMediaType));

        if (request.ContentLength > MaxRequestBodyBytes)
            return (null, TooLarge());

        using var buffer = new MemoryStream();
        var chunk = new byte[4 * 1024];
        int read;

        try
        {
            while ((read = await request.Body.ReadAsync(chunk, cancellationToken)) > 0)
            {
                if (buffer.Length + read > MaxRequestBodyBytes)
                    return (null, TooLarge());

                buffer.Write(chunk, 0, read);
            }
        }
        catch (BadHttpRequestException ex)
        {
            return (null,
                ex.StatusCode == StatusCodes.Status413RequestEntityTooLarge
                    ? TooLarge()
                    : Unreadable());
        }

        try
        {
            return JsonSerializer.Deserialize<ClientErrorReport>(buffer.GetBuffer().AsSpan(0, (int)buffer.Length),
                    options) is { } report
                ? (report, null)
                : (null, Unreadable());
        }
        // Malformed JSON, a value of the wrong type, or a property the contract doesn't have
        catch (Exception ex) when (ex is JsonException or NotSupportedException or InvalidOperationException)
        {
            return (null, Unreadable());
        }
    }

    private static IResult TooLarge() =>
        TypedResults.Problem(statusCode: StatusCodes.Status413RequestEntityTooLarge,
            title: "Content Too Large",
            type: "https://tools.ietf.org/html/rfc9110#section-15.5.14",
            detail: "The request body is larger than 16 KB.");

    private static IResult Unreadable() =>
        TypedResults.Problem(statusCode: StatusCodes.Status400BadRequest,
            detail: "The request body isn't an error report in JSON, or has a property an error report doesn't.");

    /// <summary>
    ///     The log entry's values. The JSON formatter writes them under <c>State</c>; the message line holds only the
    ///     client and the version.
    /// </summary>
    internal sealed class ClientErrorLogState(string client, string appVersion, string errorMessage, string? stack)
        : IReadOnlyList<KeyValuePair<string, object?>>
    {
        private const string Format = "Client error in {Client} {AppVersion}";

        public int Count => 5;

        public KeyValuePair<string, object?> this[int index] => index switch
        {
            0 => new("Client", client),
            1 => new("AppVersion", appVersion),
            2 => new("ErrorMessage", errorMessage),
            3 => new("Stack", stack),
            4 => new("{OriginalFormat}", Format),
            _ => throw new ArgumentOutOfRangeException(nameof(index)),
        };

        public IEnumerator<KeyValuePair<string, object?>> GetEnumerator()
        {
            for (var i = 0; i < Count; i++)
                yield return this[i];
        }

        IEnumerator IEnumerable.GetEnumerator() => GetEnumerator();

        public override string ToString() => $"Client error in {client} {appVersion}";
    }
}
