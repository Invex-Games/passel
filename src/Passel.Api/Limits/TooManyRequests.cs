using System.Globalization;

namespace Passel.Api.Limits;

/// <summary>The 429 every limit answers with: <c>Retry-After</c> in whole seconds, at least 1, and a problem body.</summary>
public static class TooManyRequests
{
    public const string Type = "https://tools.ietf.org/html/rfc6585#section-4";

    public const string Title = "Too Many Requests";

    /// <summary>Sets <c>Retry-After</c> on the response and returns the problem.</summary>
    public static IResult Problem(HttpContext context, TimeSpan retryAfter, string detail)
    {
        context.Response.Headers.RetryAfter = RetryAfterSeconds(retryAfter).ToString(CultureInfo.InvariantCulture);

        return TypedResults.Problem(statusCode: StatusCodes.Status429TooManyRequests, title: Title, type: Type,
            detail: detail);
    }

    /// <summary>Rounded up, so a client that waits that long finds room.</summary>
    internal static int RetryAfterSeconds(TimeSpan retryAfter) => Math.Max(1, (int)Math.Ceiling(retryAfter.TotalSeconds));
}
