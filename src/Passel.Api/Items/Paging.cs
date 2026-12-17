using System.Buffers.Text;
using Microsoft.Extensions.Primitives;

namespace Passel.Api.Items;

/// <summary>
///     The feed's paging parameters. Both are bound by hand: the framework's binding answers a bad value with a 400
///     that has no <c>errors</c>, and the contract keys the message by the parameter's name.
/// </summary>
public static class Paging
{
    public const int DefaultLimit = 50;
    public const int MaxLimit = 100;

    /// <summary>The length of a cursor: 16 bytes in unpadded base64url.</summary>
    private const int CursorLength = 22;

    /// <summary>
    ///     A cursor names the position after the last item of a page: that item's Guid, in base64url. Keyset paging
    ///     on it stays right when the item itself is deleted. It looks nothing like a public id, so nobody mistakes
    ///     one for the other.
    /// </summary>
    public static string EncodeCursor(Guid after)
    {
        Span<byte> bytes = stackalloc byte[16];
        after.TryWriteBytes(bytes, bigEndian: true, out _);

        return Base64Url.EncodeToString(bytes);
    }

    public static bool TryDecodeCursor(string value, out Guid after)
    {
        after = Guid.Empty;
        Span<byte> bytes = stackalloc byte[16];

        // The decoder throws on some characters it doesn't expect, so check them first
        if (value.Length != CursorLength ||
            value.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('-' or '_')) ||
            !Base64Url.TryDecodeFromChars(value, bytes, out var written) ||
            written != 16)
            return false;

        var candidate = new Guid(bytes, bigEndian: true);

        // Only the canonical spelling: the last character carries spare bits that decoding ignores
        if (EncodeCursor(candidate) != value)
            return false;

        after = candidate;

        return true;
    }

    /// <summary>Reads <c>limit</c> and <c>cursor</c>, adding a message to <paramref name="errors" /> for each bad one.</summary>
    public static (int Limit, Guid? After) Read(IQueryCollection query, Dictionary<string, string[]> errors)
    {
        var limit = DefaultLimit;

        // Present but empty (limit=) is invalid too: the default applies only when limit is left out
        if (query.TryGetValue("limit", out var limitValues))
        {
            if (limitValues.Count != 1 ||
                !int.TryParse(limitValues[0],
                    System.Globalization.NumberStyles.None,
                    System.Globalization.CultureInfo.InvariantCulture,
                    out limit) ||
                limit is < 1 or > MaxLimit)
                errors["limit"] = [$"The limit must be a whole number from 1 to {MaxLimit}."];
        }

        Guid? after = null;

        if (query.TryGetValue("cursor", out var cursorValues) && cursorValues.Count > 0)
        {
            if (cursorValues.Count == 1 && TryDecodeCursor(cursorValues[0] ?? "", out var decoded))
                after = decoded;
            else
                errors["cursor"] = ["The cursor isn't one this API gave out."];
        }

        return (limit, after);
    }
}
