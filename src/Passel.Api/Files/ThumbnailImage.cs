using SkiaSharp;

namespace Passel.Api.Files;

/// <summary>
///     Draws an image's thumbnail (decision 0019): the right way up, in sRGB, at most <see cref="Side" /> pixels a side,
///     as WebP with nothing of the original's metadata.
/// </summary>
/// <remarks>
///     This is native code reading bytes that anyone may have made, so it runs only in the process that
///     <see cref="ThumbnailProcess" /> starts for each image, never in the API's own.
/// </remarks>
internal static class ThumbnailImage
{
    /// <summary>
    ///     The longer side at most: a card's content on a phone 412 dp wide is 340 dp wide, and 1,020 pixels at 3x. A
    ///     smaller image keeps its size.
    /// </summary>
    public const int Side = 1024;

    /// <summary>The largest image that is decoded: a camera's 200 megapixels fit.</summary>
    public const long MaxPixels = 256L * 1024 * 1024;

    /// <summary>
    ///     The most pixels that are decoded at 4 bytes each, so 200 MB. Only a JPEG's are fewer than the image has: it is
    ///     decoded at an eighth of its size or more, whichever is enough.
    /// </summary>
    public const long MaxDecodedPixels = 50L * 1024 * 1024;

    private const int Quality = 75;

    /// <summary>The thumbnail of the image in a file, or null when it is no image this can decode, or too large a one.</summary>
    public static byte[]? Make(string path)
    {
        // Mapped, not read: the file's pages are the kernel's to drop when memory is short
        using var file = SKData.Create(path);

        if (file is null)
            return null;

        // Reads the header only
        using var codec = SKCodec.Create(file);

        if (codec is not
            {
                EncodedFormat: SKEncodedImageFormat.Jpeg or SKEncodedImageFormat.Png or SKEncodedImageFormat.Webp or
                SKEncodedImageFormat.Gif,
                Info: { Width: > 0 and var width, Height: > 0 and var height },
            } || (long)width * height > MaxPixels)
            return null;

        var scale = Math.Min(1, (float)Side / Math.Max(width, height));
        var isJpeg = codec.EncodedFormat == SKEncodedImageFormat.Jpeg;

        // A JPEG decodes at any eighth of its size. The nearest one could be too small, so this asks for the next one up
        var decodedSize = codec.GetScaledDimensions(isJpeg ? MathF.Ceiling(scale * 8) / 8 : scale);

        // A lossless WebP is decoded whole before it is scaled, whatever size is asked for
        if ((isJpeg ? (long)decodedSize.Width * decodedSize.Height : (long)width * height) > MaxDecodedPixels)
            return null;

        using var srgb = SKColorSpace.CreateSrgb();
        using var decoded = new SKBitmap();

        var info = new SKImageInfo(decodedSize.Width, decodedSize.Height, SKColorType.Rgba8888,
            codec.Info.AlphaType == SKAlphaType.Opaque ? SKAlphaType.Opaque : SKAlphaType.Premul, srgb);

        // The first frame, without asking how many there are, which would read all of a long animation
        if (!decoded.TryAllocPixels(info) ||
            codec.GetPixels(info, decoded.GetPixels(), decoded.RowBytes, new SKCodecOptions(0)) != SKCodecResult.Success)
            return null;

        return Encode(decoded, codec.EncodedOrigin, Scaled(width, scale), Scaled(height, scale), file.Size);
    }

    private static int Scaled(int length, float scale) => Math.Max(1, (int)MathF.Round(length * scale));

    private static byte[] Encode(SKBitmap decoded, SKEncodedOrigin origin, int width, int height, long originalBytes)
    {
        // The last four of the eight ways a camera is held lie on their side
        var info = origin >= SKEncodedOrigin.LeftTop ? new SKImageInfo(height, width) : new SKImageInfo(width, height);

        // No colour space from here on: these are sRGB's values already, and a colour profile would be 500 bytes of WebP
        using var thumbnail = new SKBitmap(info.WithColorType(SKColorType.Rgba8888).WithAlphaType(decoded.AlphaType));

        using (var image = SKImage.FromPixels(decoded.Info.WithColorSpace(null), decoded.GetPixels(), decoded.RowBytes))
        using (var canvas = new SKCanvas(thumbnail))
        using (var paint = new SKPaint())
        {
            // The bitmap's memory isn't cleared, so the pixels replace what is there, transparent ones too
            paint.BlendMode = SKBlendMode.Src;
            canvas.Concat(Upright(origin, width, height));
            canvas.DrawImage(image, SKRect.Create(width, height),
                new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear), paint);
        }

        using var pixels = thumbnail.PeekPixels();
        var lossy = Encode(pixels, SKWebpEncoderCompression.Lossy);

        // A QR code or a drawing in a few colours is smaller, and sharper, without loss
        return lossy.Length > originalBytes && Encode(pixels, SKWebpEncoderCompression.Lossless) is var lossless &&
               lossless.Length < lossy.Length
            ? lossless
            : lossy;
    }

    private static byte[] Encode(SKPixmap pixels, SKWebpEncoderCompression compression)
    {
        using var webp = pixels.Encode(new SKWebpEncoderOptions(compression, Quality)) ??
                         throw new InvalidOperationException("Skia could not encode a thumbnail");

        return webp.ToArray();
    }

    /// <summary>Turns an image of this size, as it is stored, the right way up (EXIF's Orientation, 1 to 8).</summary>
    private static SKMatrix Upright(SKEncodedOrigin origin, float width, float height) => origin switch
    {
        SKEncodedOrigin.TopRight => new(-1, 0, width, 0, 1, 0, 0, 0, 1),
        SKEncodedOrigin.BottomRight => new(-1, 0, width, 0, -1, height, 0, 0, 1),
        SKEncodedOrigin.BottomLeft => new(1, 0, 0, 0, -1, height, 0, 0, 1),
        SKEncodedOrigin.LeftTop => new(0, 1, 0, 1, 0, 0, 0, 0, 1),
        SKEncodedOrigin.RightTop => new(0, -1, height, 1, 0, 0, 0, 0, 1),
        SKEncodedOrigin.RightBottom => new(0, -1, height, -1, 0, width, 0, 0, 1),
        SKEncodedOrigin.LeftBottom => new(0, 1, 0, -1, 0, width, 0, 0, 1),
        _ => SKMatrix.Identity,
    };
}
