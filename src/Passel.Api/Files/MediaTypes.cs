using System.Buffers;
using System.Text;

namespace Passel.Api.Files;

/// <summary>
///     Tells a file's type from its first bytes. What the client says it is, by a header or the name's extension, is
///     never used, so a download's <c>Content-Type</c> is one of the few here.
/// </summary>
/// <remarks>
///     Never a type a browser would run: HTML and SVG are text, so they are <c>text/plain</c>. Office documents are zips
///     inside, and say so.
/// </remarks>
public static class MediaTypes
{
    /// <summary>How many of a file's first bytes <see cref="Sniff" /> looks at.</summary>
    public const int HeadBytes = 4096;

    /// <summary>The type of anything not recognised.</summary>
    public const string Unknown = "application/octet-stream";

    /// <summary>The type of a file that starts with <paramref name="head" />.</summary>
    public static string Sniff(ReadOnlySpan<byte> head)
    {
        if (head.IsEmpty)
            return Unknown;

        if (head.StartsWith((ReadOnlySpan<byte>)[0xFF, 0xD8, 0xFF]))
            return "image/jpeg";

        if (head.StartsWith((ReadOnlySpan<byte>)[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
            return "image/png";

        if (head.StartsWith("GIF87a"u8) || head.StartsWith("GIF89a"u8))
            return "image/gif";

        if (head.StartsWith("II*\0"u8) || head.StartsWith("MM\0*"u8))
            return "image/tiff";

        // "BM" alone could start a text, so the reserved bytes and the size of the header after it must fit too
        if (head.Length >= 18 && head.StartsWith("BM"u8) && head[6..10].SequenceEqual("\0\0\0\0"u8) &&
            head[14] is 12 or 40 or 52 or 56 or 64 or 108 or 124 && head[15..18].SequenceEqual("\0\0\0"u8))
            return "image/bmp";

        if (head.Length >= 12 && head.StartsWith("RIFF"u8))
        {
            var form = head[8..12];

            if (form.SequenceEqual("WEBP"u8))
                return "image/webp";

            if (form.SequenceEqual("WAVE"u8))
                return "audio/wav";

            if (form.SequenceEqual("AVI "u8))
                return "video/x-msvideo";
        }

        if (head.Length >= 12 && head[4..8].SequenceEqual("ftyp"u8))
            return Brand(Encoding.ASCII.GetString(head[8..12]));

        if (head.StartsWith((ReadOnlySpan<byte>)[0x1A, 0x45, 0xDF, 0xA3]))
            return head[..Math.Min(head.Length, 64)].IndexOf("webm"u8) >= 0 ? "video/webm" : "video/x-matroska";

        // An ID3 tag's version, 2 to 4, follows its name: a text may start with "ID3" too
        if (head.Length >= 4 && head.StartsWith("ID3"u8) && head[3] is 2 or 3 or 4)
            return "audio/mpeg";

        if (head.Length >= 2 && head[0] == 0xFF)
        {
            if (head[1] is 0xFB or 0xFA or 0xF3 or 0xF2)
                return "audio/mpeg";

            if (head[1] is 0xF1 or 0xF9)
                return "audio/aac";
        }

        if (head.StartsWith("OggS"u8))
            return "audio/ogg";

        if (head.StartsWith("fLaC"u8))
            return "audio/flac";

        if (head.StartsWith("%PDF-"u8))
            return "application/pdf";

        // An archive with no entries is only its end record
        if (head.StartsWith("PK\u0003\u0004"u8) || head.StartsWith("PK\u0005\u0006"u8))
            return "application/zip";

        if (head.StartsWith((ReadOnlySpan<byte>)[0x1F, 0x8B]))
            return "application/gzip";

        if (head.StartsWith((ReadOnlySpan<byte>)[0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]))
            return "application/x-7z-compressed";

        if (head.StartsWith("Rar!\u001A\u0007"u8))
            return "application/vnd.rar";

        return IsText(head) ? "text/plain" : Unknown;
    }

    /// <summary>The type of an ISO media file (MP4 and its relatives), by its major brand.</summary>
    private static string Brand(string brand) => brand switch
    {
        "avif" or "avis" => "image/avif",
        "heic" or "heix" or "heim" or "heis" or "hevc" or "hevx" or "hevm" or "hevs" => "image/heic",
        "mif1" or "msf1" => "image/heif",
        "qt  " => "video/quicktime",
        "M4A " or "M4B " => "audio/mp4",
        ['3', 'g', 'p' or '2', _] => "video/3gpp",
        _ => "video/mp4",
    };

    /// <summary>UTF-8 with no control characters but the ones text has. The head may end inside a character.</summary>
    private static bool IsText(ReadOnlySpan<byte> head)
    {
        while (!head.IsEmpty)
        {
            var status = Rune.DecodeFromUtf8(head, out var rune, out var length);

            if (status != OperationStatus.Done)
                return status == OperationStatus.NeedMoreData;

            if (rune.Value is < 0x20 and not ('\t' or '\n' or '\r' or '\f') or 0x7F)
                return false;

            head = head[length..];
        }

        return true;
    }
}
