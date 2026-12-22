using System.Text.RegularExpressions;

namespace Atom.Helpers;

/// <summary>
///     When to try something again that a container registry failed, and how long to wait first. It has no Atom types,
///     so the build's tests compile it on its own (<c>tests/Passel.Build.Tests</c>).
/// </summary>
/// <remarks>
///     Every failure is tried again except a refused sign-in or a missing permission, which waiting doesn't change. The
///     faults that do pass can't be listed: on 22 December 2026 two pushes to ghcr.io ended with only
///     <c>unknown blob</c>, and the one that was run again went through three minutes later.
/// </remarks>
internal static partial class RegistryRetry
{
    /// <summary>How often something is tried in all. The waits between add up to 3 minutes 45 seconds.</summary>
    public const int MaxTries = 5;

    /// <summary>
    ///     How long to wait after the failed try number <paramref name="tried" /> (1 is the first), which ended with
    ///     <paramref name="answer" />: 15 seconds, then twice as long each time. Null when there is nothing to wait for,
    ///     because it was the last try or because the registry refused the sign-in or the permission.
    /// </summary>
    public static TimeSpan? WaitAfter(int tried, string answer)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(tried, 1);

        return tried >= MaxTries || IsRefusal(answer)
            ? null
            : TimeSpan.FromSeconds(15 << (tried - 1));
    }

    /// <summary>Whether <paramref name="answer" /> refuses the sign-in or the permission.</summary>
    public static bool IsRefusal(string answer) => Refusal().IsMatch(answer);

    // The registry protocol's own codes (UNAUTHORIZED, DENIED), HTTP's 401 and 403 by name, and docker's own words.
    // By name only: the numbers could be part of a digest or a size
    [GeneratedRegex(
        "unauthorized|authentication required|no basic auth credentials|incorrect username or password|denied|forbidden|insufficient_scope",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Refusal();
}
