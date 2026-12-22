using System.Buffers.Binary;
using System.IO.Compression;
using System.IO.Hashing;
using System.Runtime.InteropServices;
using System.Text;
using SkiaSharp;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>Images made for the thumbnails' tests, some of which no camera or honest program would write.</summary>
internal static class Pictures
{
    /// <summary>What <see cref="Photo" /> hides in its metadata, where it could be a home's address.</summary>
    public const string Secret = "51.5014N 0.1419W";

    /// <summary>An image drawn pixel by pixel. Lossless in PNG, and in WebP at quality 100.</summary>
    public static byte[] Draw(int width, int height, SKEncodedImageFormat format, Func<int, int, SKColor> color,
        int quality = 100, SKColorSpace? colorSpace = null)
    {
        using var bitmap = new SKBitmap(new SKImageInfo(width, height, SKColorType.Rgba8888, SKAlphaType.Unpremul,
            colorSpace));

        // The bytes themselves: SKBitmap.Pixels would take them for sRGB and convert them to the colour space
        var pixels = new byte[width * height * 4];

        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                var pixel = color(x, y);
                new[] { pixel.Red, pixel.Green, pixel.Blue, pixel.Alpha }.CopyTo(pixels, (y * width + x) * 4);
            }

        Marshal.Copy(pixels, 0, bitmap.GetPixels(), pixels.Length);
        using var data = bitmap.Encode(format, quality);

        return data.ToArray();
    }

    /// <summary>Something like a photo: smooth, with some detail, and never the same twice for two seeds.</summary>
    public static byte[] Photo(int width, int height, SKEncodedImageFormat format, int seed = 0) =>
        Draw(width, height, format, (x, y) => new((byte)(x * 255 / width), (byte)(y * 255 / height),
            (byte)((x * 7 + y * 13 + seed * 31) % 64 + 96)), quality: 90);

    /// <summary>
    ///     A JPEG with an EXIF block that says which way up it is and where it was taken, a comment and an XMP packet,
    ///     which hold <see cref="Secret" /> too.
    /// </summary>
    public static byte[] WithMetadata(byte[] jpeg, int orientation)
    {
        // Little-endian TIFF: one directory with Orientation (a short) and ImageDescription (text, after the directory)
        var text = Encoding.ASCII.GetBytes(Secret + "\0");
        var tiff = new byte[8 + 2 + 2 * 12 + 4 + text.Length];
        "II*\0"u8.CopyTo(tiff);
        BinaryPrimitives.WriteUInt32LittleEndian(tiff.AsSpan(4), 8);
        BinaryPrimitives.WriteUInt16LittleEndian(tiff.AsSpan(8), 2);
        Entry(tiff.AsSpan(10), tag: 0x010E, type: 2, count: text.Length, value: 38);
        Entry(tiff.AsSpan(22), tag: 0x0112, type: 3, count: 1, value: orientation);
        text.CopyTo(tiff, 38);

        return
        [
            .. jpeg.AsSpan(0, 2),
            .. Segment(0xE1, [.. "Exif\0\0"u8, .. tiff]),
            .. Segment(0xE1, [.. "http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>"u8, .. text]),
            .. Segment(0xFE, text),
            .. jpeg.AsSpan(2),
        ];

        static void Entry(Span<byte> entry, ushort tag, ushort type, int count, int value)
        {
            BinaryPrimitives.WriteUInt16LittleEndian(entry, tag);
            BinaryPrimitives.WriteUInt16LittleEndian(entry[2..], type);
            BinaryPrimitives.WriteInt32LittleEndian(entry[4..], count);
            BinaryPrimitives.WriteInt32LittleEndian(entry[8..], value);
        }

        static byte[] Segment(byte marker, byte[] content) =>
            [0xFF, marker, (byte)((content.Length + 2) >> 8), (byte)(content.Length + 2), .. content];
    }

    /// <summary>The same JPEG, but its header claims another size. Its data ends long before that much is drawn.</summary>
    public static byte[] ClaimSize(byte[] jpeg, ushort width, ushort height)
    {
        var copy = jpeg.ToArray();
        var frame = copy.AsSpan().IndexOf((ReadOnlySpan<byte>)[0xFF, 0xC0]);
        BinaryPrimitives.WriteUInt16BigEndian(copy.AsSpan(frame + 5), height);
        BinaryPrimitives.WriteUInt16BigEndian(copy.AsSpan(frame + 7), width);

        return copy;
    }

    /// <summary>
    ///     A greyscale PNG whose header says one size, with this many rows of nothing behind it: a few kilobytes that
    ///     unpack to as much as they say.
    /// </summary>
    public static byte[] Bomb(int width, int height, int rows)
    {
        using var packed = new MemoryStream();

        using (var zlib = new ZLibStream(packed, CompressionLevel.SmallestSize, leaveOpen: true))
        {
            var row = new byte[width + 1];

            for (var i = 0; i < rows; i++)
                zlib.Write(row);
        }

        var header = new byte[13];
        BinaryPrimitives.WriteInt32BigEndian(header, width);
        BinaryPrimitives.WriteInt32BigEndian(header.AsSpan(4), height);
        header[8] = 8;

        return
        [
            0x89, .. "PNG\r\n\x1A\n"u8, .. Chunk("IHDR"u8, header), .. Chunk("IDAT"u8, packed.ToArray()),
            .. Chunk("IEND"u8, []),
        ];

        static byte[] Chunk(ReadOnlySpan<byte> type, byte[] content)
        {
            byte[] checkedPart = [.. type, .. content];
            var chunk = new byte[4 + checkedPart.Length + 4];
            BinaryPrimitives.WriteInt32BigEndian(chunk, content.Length);
            checkedPart.CopyTo(chunk, 4);
            BinaryPrimitives.WriteUInt32BigEndian(chunk.AsSpan(4 + checkedPart.Length), Crc32.HashToUInt32(checkedPart));

            return chunk;
        }
    }

    /// <summary>
    ///     A progressive JPEG of plain grey, a bit for each of its three colours' 8 by 8 blocks. A decoder keeps the whole
    ///     image's coefficients until the last scan, 6 bytes a pixel, however small it is asked to draw it.
    /// </summary>
    public static byte[] ProgressiveBomb(ushort width, ushort height)
    {
        byte[] size = [(byte)(height >> 8), (byte)height, (byte)(width >> 8), (byte)width];

        return
        [
            0xFF, 0xD8,

            // A quantization table of ones, the frame, and a Huffman table with one code: "0" is "no change"
            0xFF, 0xDB, 0, 67, 0, .. Enumerable.Repeat((byte)1, 64),
            0xFF, 0xC2, 0, 17, 8, .. size, 3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0,
            0xFF, 0xC4, 0, 20, 0, 1, .. new byte[15], 0,

            // The one scan: each block's average, of all three colours
            0xFF, 0xDA, 0, 12, 3, 1, 0, 2, 0, 3, 0, 0, 0, 0,
            .. new byte[((width + 7) / 8 * ((height + 7) / 8) * 3 + 7) / 8],
            0xFF, 0xD9,
        ];
    }

    /// <summary>An animated GIF, one plain colour a frame, each shown for a tenth of a second.</summary>
    public static byte[] Animation(int width, int height, params SKColor[] frames)
    {
        using var gif = new MemoryStream();
        gif.Write("GIF89a"u8);
        Short(width);
        Short(height);

        // A palette of 128 colours, of which frame i uses number i
        gif.Write([0x80 | 6, 0, 0]);

        for (var i = 0; i < 128; i++)
            gif.Write(i < frames.Length ? [frames[i].Red, frames[i].Green, frames[i].Blue] : [0, 0, 0]);

        for (var i = 0; i < frames.Length; i++)
        {
            gif.Write([0x21, 0xF9, 4, 0, 10, 0, 0, 0, 0x2C, 0, 0, 0, 0]);
            Short(width);
            Short(height);
            gif.Write([0, 7]);

            // LZW, unpacked: a clear code (128) before each run keeps every code at 8 bits
            for (var left = width * height; left > 0; left -= 100)
            {
                var run = Math.Min(left, 100);
                gif.WriteByte((byte)(run + 1));
                gif.WriteByte(128);
                gif.Write(Enumerable.Repeat((byte)i, run).ToArray());
            }

            gif.Write([1, 129, 0]);
        }

        gif.WriteByte(0x3B);

        return gif.ToArray();

        void Short(int value) => gif.Write([(byte)value, (byte)(value >> 8)]);
    }

    /// <summary>An animated WebP of these images, each a WebP of one plain "VP8 " or "VP8L" chunk and of the same size.</summary>
    public static byte[] Animation(int width, int height, params byte[][] frames)
    {
        byte[] body =
        [
            .. "WEBP"u8,
            .. Chunk("VP8X"u8, [0x02, 0, 0, 0, .. Three(width - 1), .. Three(height - 1)]),
            .. Chunk("ANIM"u8, [0, 0, 0, 0, 0, 0]),
            .. frames.SelectMany(f => Chunk("ANMF"u8,
                [0, 0, 0, 0, 0, 0, .. Three(width - 1), .. Three(height - 1), .. Three(100), 0, .. f.AsSpan(12)])),
        ];

        return Chunk("RIFF"u8, body);

        static byte[] Three(int value) => [(byte)value, (byte)(value >> 8), (byte)(value >> 16)];

        static byte[] Chunk(ReadOnlySpan<byte> name, byte[] content) =>
            [.. name, .. BitConverter.GetBytes(content.Length), .. content, .. new byte[content.Length % 2]];
    }

    /// <summary>The names of a WebP's chunks, in order.</summary>
    public static List<string> Chunks(byte[] webp)
    {
        Assert.Equal("RIFF", Encoding.ASCII.GetString(webp, 0, 4));
        Assert.Equal("WEBP", Encoding.ASCII.GetString(webp, 8, 4));
        Assert.Equal(webp.Length, BinaryPrimitives.ReadInt32LittleEndian(webp.AsSpan(4)) + 8);
        var chunks = new List<string>();

        for (var at = 12; at < webp.Length;)
        {
            chunks.Add(Encoding.ASCII.GetString(webp, at, 4));
            var length = BinaryPrimitives.ReadInt32LittleEndian(webp.AsSpan(at + 4));
            at += 8 + length + length % 2;
        }

        return chunks;
    }
}
