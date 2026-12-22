using System.Buffers;
using System.Globalization;
using System.Text;

namespace Passel.Api.Files;

/// <summary>
///     What the files of an export are called in its zip (decision 0019): the names they were sent with, changed only
///     where a file of that name might not extract on Windows, macOS, Linux or Android, or would replace another.
/// </summary>
internal static class ExportNames
{
    /// <summary>The longest name that Linux and Android take, in bytes of UTF-8.</summary>
    public const int MaxBytes = 255;

    /// <summary>
    ///     The longest name in UTF-16 code units. Windows allows 255, but Explorer only 259 for a whole path, and one
    ///     path over that stops it from extracting anything. This leaves over 100 for the folder.
    /// </summary>
    public const int MaxLength = 150;

    /// <summary>What a name becomes that has nothing left to see, such as one of dots only.</summary>
    private const string Fallback = "file";

    private const char Substitute = '_';

    /// <summary>An extension longer than this, with its dot, isn't one, but the end of a name that has a dot in it.</summary>
    private const int MaxExtensionLength = 16;

    /// <summary>Room for a number in brackets, however large, so that a cut name is cut the same for each number.</summary>
    private const int NumberLength = 13;

    /// <summary>What Windows refuses in a name, Android with it, and what would make it a path.</summary>
    private static readonly SearchValues<char> Refused = SearchValues.Create("""/\:*?"<>|""");

    /// <summary>
    ///     The names for files that were sent with these, in the same order. Where several are the same, the first keeps
    ///     its name and the others get a number, which is never one that makes another file's own name.
    /// </summary>
    /// <param name="sent">
    ///     The oldest first, so that a file sent later doesn't change the names of the others, unless its own name is one
    ///     of those with a number.
    /// </param>
    /// <param name="reserved">A name that no file gets.</param>
    public static string[] Choose(IReadOnlyList<string> sent, string reserved)
    {
        var names = new string[sent.Count];
        var keys = new string[sent.Count];

        for (var i = 0; i < names.Length; i++)
        {
            names[i] = Clean(sent[i]);
            keys[i] = Key(names[i]);
        }

        var taken = new HashSet<string>(keys) { Key(reserved) };
        var seen = new HashSet<string> { Key(reserved) };
        var numbers = new Dictionary<string, int>();

        for (var i = 0; i < names.Length; i++)
        {
            if (seen.Add(keys[i]))
                continue;

            var (stem, extension) = Split(names[i]);
            stem = Cut(stem, extension, NumberLength);

            // Counted for the name as cut, since long names that differ only in what was cut off share their numbers:
            // starting each at 2 would try all the others' again. So a number is only ever tried in vain when a file's
            // own name has it, and that once
            var counter = Key(stem + extension);
            var number = numbers.GetValueOrDefault(counter, 1);

            do
            {
                number++;
                names[i] = string.Create(CultureInfo.InvariantCulture, $"{stem} ({number}){extension}");
            } while (!taken.Add(Key(names[i])));

            numbers[counter] = number;
        }

        return names;
    }

    /// <summary>The name, or the nearest to it that every system can save.</summary>
    internal static string Clean(string name)
    {
        var allowed = new StringBuilder(name.Length);

        // Half a surrogate pair comes out of this as U+FFFD
        foreach (var rune in name.EnumerateRunes())
            allowed.Append(IsRefused(rune) ? Substitute.ToString() : rune.ToString());

        var clean = Fit(Trim(allowed.ToString()));

        if (clean.EnumerateRunes().All(IsIgnored))
            return Fallback;

        if (IsDevice(clean))
            clean = Substitute + Fit(clean, spare: 1);

        // unzip takes the 1 in "notes;1" for a version, as VMS has them, and saves "notes"
        if (clean.AsSpan().TrimEnd("0123456789") is [.., ';'] versioned)
            clean = string.Concat(versioned[..^1], [Substitute], clean.AsSpan(versioned.Length));

        return clean;
    }

    /// <summary>What two names have in common when some system takes them for the same.</summary>
    /// <remarks>
    ///     Windows and macOS ignore case, macOS the Unicode form too, and Android also the characters that aren't seen,
    ///     and takes ß for ss. This goes further than any of them, with the compatibility forms (² is 2): a number too
    ///     many does no harm, but one too few loses a file.
    /// </remarks>
    internal static string Key(string name)
    {
        var folded = new StringBuilder(name.Length);

        foreach (var rune in name.Normalize(NormalizationForm.FormKD).EnumerateRunes())
            if (!IsIgnored(rune))
                // Some letters have only their upper case in common, as σ and ς do
                folded.Append(Rune.ToLowerInvariant(Rune.ToUpperInvariant(rune)).ToString());

        return folded.Replace("ß", "ss").ToString().Normalize(NormalizationForm.FormKD);
    }

    private static bool IsRefused(Rune rune) =>
        Rune.IsControl(rune) ||
        rune.IsBmp && Refused.Contains((char)rune.Value) ||
        // These turn the direction of text around, so that a program's name can seem to end in .txt. Windows Defender
        // deletes such a file
        rune.Value is (>= 0x202A and <= 0x202E) or (>= 0x2066 and <= 0x2069)
            // Not characters, and .NET throws at the first of them when it normalizes a name
            or 0xFFFE or 0xFFFF;

    /// <summary>What Unicode calls default ignorable, or a little more.</summary>
    private static bool IsIgnored(Rune rune) =>
        Rune.GetUnicodeCategory(rune) == UnicodeCategory.Format ||
        rune.Value is 0x034F or 0x115F or 0x1160 or 0x17B4 or 0x17B5 or (>= 0x180B and <= 0x180F) or 0x2065
            or (>= 0xFE00 and <= 0xFE0F) or (>= 0xFFF0 and <= 0xFFF8) or (>= 0xE0000 and <= 0xE0FFF);

    /// <summary>Without the space around it and the dots after it, which Windows leaves out.</summary>
    private static string Trim(string name)
    {
        var from = 0;
        var to = name.Length;

        while (from < to && IsSpace(name[from]))
            from++;

        while (from < to && (IsSpace(name[to - 1]) || name[to - 1] == '.'))
            to--;

        return name[from..to];

        // Explorer counts a byte order mark as space
        static bool IsSpace(char c) => char.IsWhiteSpace(c) || c == '\uFEFF';
    }

    private static (string Stem, string Extension) Split(string name)
    {
        var dot = name.LastIndexOf('.');

        return dot > 0 && name.Length - dot <= MaxExtensionLength && !name.AsSpan(dot).ContainsAnyWhiteSpace()
            ? (name[..dot], name[dot..])
            : (name, "");
    }

    /// <summary>The name, cut before its extension when it is too long. The cut can leave a space or a dot at the end.</summary>
    private static string Fit(string name, int spare = 0)
    {
        var (stem, extension) = Split(name);

        return Trim(Cut(stem, extension, spare) + extension);
    }

    /// <summary>As much of the start of a name, in whole characters, as fits before the extension.</summary>
    /// <param name="spare">What to leave free besides, in ASCII characters.</param>
    private static string Cut(string stem, string extension, int spare)
    {
        var length = MaxLength - spare - extension.Length;
        var bytes = MaxBytes - spare - Encoding.UTF8.GetByteCount(extension);
        var kept = 0;

        foreach (var rune in stem.EnumerateRunes())
        {
            length -= rune.Utf16SequenceLength;
            bytes -= rune.Utf8SequenceLength;

            if (length < 0 || bytes < 0)
                break;

            kept += rune.Utf16SequenceLength;
        }

        return stem[..kept];
    }

    /// <summary>
    ///     Whether Windows takes the name for a device: up to its first dot, without the spaces before that. Windows 11
    ///     has let go of most of these, but Windows 10 hasn't, nor has <c>Expand-Archive</c>.
    /// </summary>
    private static bool IsDevice(string name)
    {
        var dot = name.IndexOf('.');
        var device = name.AsSpan(0, dot < 0 ? name.Length : dot).TrimEnd(' ').ToString().ToUpperInvariant();

        return device is "CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$"
            or ['C', 'O', 'M', (>= '0' and <= '9') or '¹' or '²' or '³']
            or ['L', 'P', 'T', (>= '0' and <= '9') or '¹' or '²' or '³'];
    }
}
