using System.Diagnostics;
using System.Text;
using Passel.Api.Files;

namespace Passel.Api.Tests;

/// <summary>What the files of an export are called: names that every system can save, no two of them the same to any.</summary>
public sealed class ExportNamesTests
{
    private const string Reserved = "missing.txt";

    [Theory]
    // As they are
    [InlineData("Café menu.pdf", "Café menu.pdf")]
    [InlineData("日本語 👩‍👩‍👧.png", "日本語 👩‍👩‍👧.png")]
    [InlineData(".env", ".env")]
    [InlineData("-rf photo [1] 100% $HOME & co;.jpg", "-rf photo [1] 100% $HOME & co;.jpg")]
    [InlineData("console.txt", "console.txt")]
    [InlineData("COM10", "COM10")]
    // What Windows refuses, and what the API does already
    [InlineData("a:b*c?d\"e<f>g|h.txt", "a_b_c_d_e_f_g_h.txt")]
    [InlineData("../..\\up\0\u0085.txt", ".._.._up__.txt")]
    [InlineData("no\uFFFEcharacter\uFFFF", "no_character_")]
    // What makes a program look like a text, but not the marks that names in Arabic or Hebrew can have
    [InlineData("\u202Etxt.exe", "_txt.exe")]
    [InlineData("a\u2066b\u2069\u200F.txt", "a_b_\u200F.txt")]
    // What Windows leaves out, around the name or at its end
    [InlineData("dots...", "dots")]
    [InlineData("photo.jpg . ", "photo.jpg")]
    [InlineData(" \u00A0\u3000\uFEFFspaces.txt\u3000\u00A0", "spaces.txt")]
    [InlineData("...", "file")]
    [InlineData(". .", "file")]
    [InlineData("\u200B\u200D.", "file")]
    // What it takes for a device
    [InlineData("CON", "_CON")]
    [InlineData("nul.txt", "_nul.txt")]
    [InlineData("Aux.tar.gz", "_Aux.tar.gz")]
    [InlineData("com1 .log", "_com1 .log")]
    [InlineData("LPT³", "_LPT³")]
    [InlineData("conin$", "_conin$")]
    // What unzip takes for a version
    [InlineData("notes;1", "notes_1")]
    [InlineData("notes;", "notes_")]
    [InlineData("a;1;b;22", "a;1;b_22")]
    public void A_name_changes_only_where_a_system_could_not_save_it(string sent, string expected) =>
        Assert.Equal(expected, ExportNames.Clean(sent));

    [Fact]
    public void Any_character_anywhere_in_a_name_gives_one_that_can_be_saved()
    {
        // The halves of surrogate pairs, on their own, included
        for (var c = 0; c <= char.MaxValue; c++)
        {
            var name = ExportNames.Clean($"{(char)c}a{(char)c}b{(char)c}");

            Assert.False(name.AsSpan().ContainsAny("""/\:*?"<>|""") || name.Any(char.IsControl), $"U+{c:X4}");
            Assert.False(name[^1] == '.' || char.IsWhiteSpace(name[0]) || char.IsWhiteSpace(name[^1]), $"U+{c:X4}");

            // .NET throws for some when it compares names, which would keep whoever sent one from ever exporting anything
            Assert.NotEmpty(ExportNames.Key(name));
        }
    }

    [Theory]
    // In UTF-16 code units, which are what the API counts, and in bytes of UTF-8
    [InlineData("x", 150, 150)]
    [InlineData("é", 127, 254)]
    [InlineData("日", 85, 255)]
    [InlineData("😀", 126, 252)]
    public void A_long_name_is_cut_between_characters(string character, int length, int bytes)
    {
        var name = ExportNames.Clean(string.Concat(Enumerable.Repeat(character, 255 / character.Length)));

        Assert.Equal(string.Concat(Enumerable.Repeat(character, length / character.Length)), name);
        Assert.Equal(bytes, Encoding.UTF8.GetByteCount(name));
    }

    [Theory]
    [InlineData("x")]
    [InlineData("é")]
    [InlineData("日")]
    [InlineData("😀")]
    public void A_long_name_keeps_its_extension_and_leaves_room_for_its_number(string character)
    {
        var sent = string.Concat(Enumerable.Repeat(character, 250 / character.Length)) + ".jpeg";

        var names = ExportNames.Choose([sent, sent], Reserved);

        Assert.EndsWith($"{character}.jpeg", names[0]);
        Assert.EndsWith($"{character} (2).jpeg", names[1]);
        Assert.All(names, name =>
        {
            Assert.InRange(name.Length, 80, ExportNames.MaxLength);
            Assert.InRange(Encoding.UTF8.GetByteCount(name), 100, ExportNames.MaxBytes);
        });
    }

    /// <summary>What goes before a device's name counts too, and what is cut for it leaves nothing at the end to trim.</summary>
    [Theory]
    [InlineData("é", "")]
    [InlineData("é", ".jpeg")]
    [InlineData("x", "")]
    [InlineData("日", ".x")]
    [InlineData(". ", "")]
    [InlineData(";", "")]
    public void A_long_name_that_starts_with_a_device_fits_with_what_goes_before_it(string character, string extension)
    {
        for (var count = 0; count + 5 + extension.Length <= 255; count++)
        {
            var name = ExportNames.Clean($"COM1.{string.Concat(Enumerable.Repeat(character, count / character.Length))}{extension}");

            Assert.StartsWith("_COM1", name);
            Assert.InRange(name.Length, 5, ExportNames.MaxLength);
            Assert.InRange(Encoding.UTF8.GetByteCount(name), 5, ExportNames.MaxBytes);
            Assert.False(name[^1] is '.' or ' ' or ';', name);
        }
    }

    [Fact]
    public void A_long_end_after_a_dot_is_no_extension_and_a_cut_leaves_no_dot_at_the_end()
    {
        Assert.Equal(new string('x', 150), ExportNames.Clean(new string('x', 200) + ".this is how the name ends"));
        Assert.Equal(new string('x', 148), ExportNames.Clean(new string('x', 148) + ". And more words than fit"));
    }

    /// <summary>Names here are apart by |, which no name in a zip has.</summary>
    [Theory]
    [InlineData("photo.jpg|photo.jpg|photo.jpg", "photo.jpg|photo (2).jpg|photo (3).jpg")]
    [InlineData("a.tar.gz|a.tar.gz|.env|.env|README|README", "a.tar.gz|a.tar (2).gz|.env|.env (2)|README|README (2)")]
    [InlineData("Dr. No|Dr. No", "Dr. No|Dr. No (2)")]
    // A number never makes another file's own name, whichever came first
    [InlineData("a.txt|a.txt|a (2).txt|a.txt", "a.txt|a (3).txt|a (2).txt|a (4).txt")]
    [InlineData("a (2).txt|a.txt|a.txt|a (2).txt", "a (2).txt|a.txt|a (3).txt|a (2) (2).txt")]
    // The same to Windows and macOS, then to macOS, then to Android
    [InlineData("Photo.JPG|photo.jpg", "Photo.JPG|photo (2).jpg")]
    [InlineData("caf\u00E9|cafe\u0301|CAFE\u0301", "caf\u00E9|cafe\u0301 (2)|CAFE\u0301 (3)")]
    [InlineData("Straße|STRASSE|ΟΔΟΣ|οδος", "Straße|STRASSE (2)|ΟΔΟΣ|οδος (2)")]
    [InlineData("\u2764\uFE0F|\u2764|so\u00ADft|soft", "\u2764\uFE0F|\u2764 (2)|so\u00ADft|soft (2)")]
    // The same only once they can be saved
    [InlineData("a:b|a*b|NUL|_nul|dot.|dot|n;1|n_1", "a_b|a_b (2)|_NUL|_nul (2)|dot|dot (2)|n_1|n_1 (2)")]
    // Not the same to any
    [InlineData("resume|résumé|日|曰", "resume|résumé|日|曰")]
    // The list of lost files is the only missing.txt, though it isn't always there
    [InlineData("missing.txt|MISSING.TXT|missing.md", "missing (2).txt|MISSING (3).TXT|missing.md")]
    public void Names_that_some_system_takes_for_the_same_get_numbers(string sent, string expected)
    {
        var names = ExportNames.Choose(sent.Split('|'), Reserved);

        Assert.Equal(expected.Split('|'), names);
        Assert.Equal(names, ExportNames.Choose(sent.Split('|'), Reserved));
    }

    [Fact]
    public void Very_many_files_of_one_name_are_numbered_in_no_time()
    {
        const int count = 30_000;

        // All of one name, the numbers half taken by other files, and names that are the same only as far as they are kept
        string[] sent =
        [
            .. Enumerable.Repeat("photo.jpg", count),
            .. Enumerable.Range(2, count).Select(i => $"photo ({2 * i}).jpg"),
            .. Enumerable.Range(0, count).SelectMany(i => Enumerable.Repeat($"{new string('x', 139)}{i}.jpg", 2)),
        ];

        var watch = Stopwatch.StartNew();
        var names = ExportNames.Choose(sent, Reserved);

        // About a second. Were each to try the numbers from the start, it would take hundreds of millions of tries
        Assert.InRange(watch.Elapsed, TimeSpan.Zero, TimeSpan.FromSeconds(20));
        Assert.Equal(names.Length, names.Select(ExportNames.Key).Distinct().Count());
    }
}
