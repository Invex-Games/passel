using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Passel.Api.ClientErrors;

/// <summary>
///     The body of <c>POST /api/client-errors</c>: which client, its version, and the error's message and stack. Any
///     other property refuses the report, so nothing a client adds by mistake reaches the log.
/// </summary>
[JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Disallow)]
public sealed record ClientErrorReport(string? Client, string? AppVersion, string? Message, string? Stack);

/// <summary>
///     The contract's rules for a report. Lengths are UTF-16 code units. They keep the API's log line for the largest
///     report under 16 KB, where Docker's json-file driver splits a line, even when every character is one the JSON
///     formatter escapes as <c>\uXXXX</c>.
/// </summary>
public static partial class ClientErrorValidation
{
    public const int MaxMessageLength = 500;
    public const int MaxStackLength = 2_000;
    public const int MaxAppVersionLength = 32;

    /// <summary>The clients that report, as the contract names them.</summary>
    public static readonly IReadOnlySet<string> Clients = new HashSet<string>(StringComparer.Ordinal)
    {
        "web",
        "extension",
        "android",
    };

    /// <summary>The messages for each field that breaks a rule, keyed by the field's JSON name. Empty when valid.</summary>
    public static Dictionary<string, string[]> Validate(ClientErrorReport report)
    {
        var errors = new Dictionary<string, string[]>();

        if (report.Client is null || !Clients.Contains(report.Client))
            errors["client"] = ["The client must be web, extension or android."];

        if (report.AppVersion is null || !AppVersionPattern().IsMatch(report.AppVersion))
            errors["appVersion"] =
            [
                $"The app version must be 1 to {MaxAppVersionLength} letters, digits and . + _ -, starting with a letter or digit.",
            ];

        if (string.IsNullOrWhiteSpace(report.Message))
            errors["message"] = ["The message must not be empty or whitespace only."];
        else if (report.Message.Length > MaxMessageLength)
            errors["message"] = [$"The message must be at most {MaxMessageLength} characters."];

        if (report.Stack?.Length > MaxStackLength)
            errors["stack"] = [$"The stack must be at most {MaxStackLength:N0} characters."];

        return errors;
    }

    // Keep in step with MaxAppVersionLength and docs/api/openapi.yaml
    [GeneratedRegex(@"\A[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}\z")]
    private static partial Regex AppVersionPattern();
}
