using System.Text;
using Passel.Api.Files;

namespace Passel.Api.Tests;

/// <summary>Telling a file's type from its first bytes (decision 0019).</summary>
public sealed class MediaTypesTests
{
    [Theory]
    [InlineData("FF D8 FF E0", "image/jpeg")]
    [InlineData("89 50 4E 47 0D 0A 1A 0A", "image/png")]
    [InlineData("47 49 46 38 39 61", "image/gif")]
    [InlineData("49 49 2A 00", "image/tiff")]
    [InlineData("42 4D 36 00 0C 00 00 00 00 00 36 00 00 00 28 00 00 00", "image/bmp")]
    [InlineData("52 49 46 46 24 00 00 00 57 45 42 50", "image/webp")]
    [InlineData("52 49 46 46 24 00 00 00 57 41 56 45", "audio/wav")]
    [InlineData("00 00 00 18 66 74 79 70 61 76 69 66", "image/avif")]
    [InlineData("00 00 00 18 66 74 79 70 68 65 69 63", "image/heic")]
    [InlineData("00 00 00 18 66 74 79 70 71 74 20 20", "video/quicktime")]
    [InlineData("00 00 00 18 66 74 79 70 4D 34 41 20", "audio/mp4")]
    [InlineData("00 00 00 18 66 74 79 70 33 67 70 34", "video/3gpp")]
    [InlineData("00 00 00 18 66 74 79 70 69 73 6F 6D", "video/mp4")]
    [InlineData("1A 45 DF A3 9F 42 82 84 77 65 62 6D", "video/webm")]
    [InlineData("1A 45 DF A3 9F 42 82 88 6D 61 74 72", "video/x-matroska")]
    [InlineData("49 44 33 04 00 00", "audio/mpeg")]
    [InlineData("FF FB 90 64", "audio/mpeg")]
    [InlineData("FF F1 50 80", "audio/aac")]
    [InlineData("4F 67 67 53 00", "audio/ogg")]
    [InlineData("66 4C 61 43 00", "audio/flac")]
    [InlineData("25 50 44 46 2D 31 2E 37", "application/pdf")]
    [InlineData("50 4B 03 04 14 00", "application/zip")]
    [InlineData("50 4B 05 06 00 00", "application/zip")]
    [InlineData("1F 8B 08 00", "application/gzip")]
    [InlineData("37 7A BC AF 27 1C", "application/x-7z-compressed")]
    [InlineData("52 61 72 21 1A 07 01 00", "application/vnd.rar")]
    [InlineData("4D 5A 90 00 03 00", "application/octet-stream")]
    [InlineData("FF", "application/octet-stream")]
    [InlineData("", "application/octet-stream")]
    public void The_first_bytes_tell_the_type(string hex, string type) =>
        Assert.Equal(type, MediaTypes.Sniff(Convert.FromHexString(hex.Replace(" ", ""))));

    [Theory]
    [InlineData("Pick up milk")]
    [InlineData("Größe: 42 €, 日本語, 🎉")]
    [InlineData("BM is how this text starts, and not a bitmap")]
    [InlineData("ID3\nis how this one starts")]
    [InlineData("<!DOCTYPE html><script>alert(1)</script>")]
    [InlineData("<svg xmlns=\"http://www.w3.org/2000/svg\" onload=\"alert(1)\"/>")]
    public void Text_is_plain_text_even_when_a_browser_would_run_it(string text) =>
        Assert.Equal("text/plain", MediaTypes.Sniff(Encoding.UTF8.GetBytes(text)));

    [Fact]
    public void A_character_cut_in_two_by_the_end_of_the_head_is_still_text()
    {
        var text = Encoding.UTF8.GetBytes(new string('a', MediaTypes.HeadBytes - 1) + "é");

        Assert.Equal("text/plain", MediaTypes.Sniff(text.AsSpan(0, MediaTypes.HeadBytes)));
    }

    [Theory]
    [InlineData("one\0two")]
    [InlineData("\u001b[31mred")]
    public void Control_characters_are_not_text(string text) =>
        Assert.Equal(MediaTypes.Unknown, MediaTypes.Sniff(Encoding.UTF8.GetBytes(text)));

    [Fact]
    public void Latin_1_is_not_taken_for_UTF_8() =>
        Assert.Equal(MediaTypes.Unknown, MediaTypes.Sniff(Encoding.Latin1.GetBytes("Größe: 42")));
}
