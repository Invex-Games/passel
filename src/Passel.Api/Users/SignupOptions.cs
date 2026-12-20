namespace Passel.Api.Users;

/// <summary>
///     The <c>Signup</c> configuration section: the signup cap and the owner's allow list past it (decision 0006).
/// </summary>
public sealed class SignupOptions
{
    public const string SectionName = "Signup";

    /// <summary>The most accounts there may be, the owner's included. Decision 0006 says 100.</summary>
    public int Cap { get; set; } = 100;

    /// <summary>
    ///     Who may create an account past the cap: Google subjects, and verified email addresses (any entry with an
    ///     <c>@</c>). Configured as a list, or as one comma-separated string, as an environment variable must be.
    /// </summary>
    public IReadOnlyList<string> AllowList { get; set; } = [];

    /// <summary>Reads the section, with <see cref="AllowList" /> from either form.</summary>
    public static SignupOptions Read(IConfiguration configuration)
    {
        var section = configuration.GetSection(SectionName);
        var options = new SignupOptions();

        if (section[nameof(Cap)] is { Length: > 0 } cap)
            options.Cap = int.TryParse(cap, System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out var value)
                ? value
                : throw new InvalidOperationException(
                    $"{SectionName}:{nameof(Cap)} must be a whole number of accounts, 0 or more");

        var allowList = section.GetSection(nameof(AllowList));
        var entries = allowList.GetChildren().Select(c => c.Value).Append(allowList.Value);

        options.AllowList = entries
            .SelectMany(e => (e ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();

        return options;
    }

    /// <summary>
    ///     Whether this identity is on the allow list: by its subject, compared exactly, or by its email when Google
    ///     says the email is verified, compared ignoring case.
    /// </summary>
    public bool Allows(Auth.GoogleIdentity identity) =>
        AllowList.Any(entry => entry.Contains('@')
            ? identity.VerifiedEmail is { } email && string.Equals(entry, email, StringComparison.OrdinalIgnoreCase)
            : string.Equals(entry, identity.Subject, StringComparison.Ordinal));
}
