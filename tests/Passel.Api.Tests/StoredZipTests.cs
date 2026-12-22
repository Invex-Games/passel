using System.Buffers.Binary;
using System.IO.Compression;
using System.Security.Cryptography;
using Passel.Api.Files;

namespace Passel.Api.Tests;

/// <summary>
///     The zip that an export is written as: the framework's own reader, which checks each entry's checksum, reads back
///     what went in, and its length is the one foretold.
/// </summary>
public sealed class StoredZipTests
{
    private static readonly DateTimeOffset At = new(2026, 12, 22, 23, 59, 58, TimeSpan.Zero);

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Entries_come_back_as_they_went_in()
    {
        // Around the size of the writer's buffer, and with a signature that a zip has between its entries
        (string Name, byte[] Bytes)[] entries =
        [
            ("empty", []),
            ("one", [1]),
            ("signature", "PK\u0007\u0008PK\u0003\u0004PK\u0005\u0006"u8.ToArray()),
            ("buffer", RandomNumberGenerator.GetBytes(FileStorage.BufferBytes)),
            ("more", RandomNumberGenerator.GetBytes(3 * FileStorage.BufferBytes + 1)),
        ];

        var bytes = await Zip(entries);

        Assert.Equal(StoredZip.Length(entries.Select(e => (e.Name, (long)e.Bytes.Length))), bytes.Length);
        using var zip = new ZipArchive(new MemoryStream(bytes));
        Assert.Equal(entries.Select(e => e.Name), zip.Entries.Select(e => e.FullName));

        foreach (var (entry, (_, expected)) in zip.Entries.Zip(entries))
        {
            Assert.Equal(expected.Length, entry.Length);
            Assert.Equal(expected.Length, entry.CompressedLength);
            Assert.Equal(At.DateTime, entry.LastWriteTime.DateTime);
            var content = new MemoryStream();
            await using (var stream = await entry.OpenAsync(Ct))
                await stream.CopyToAsync(content, Ct);

            Assert.Equal(expected, content.ToArray());
        }
    }

    /// <summary>So a reader that goes from front to back knows where each entry ends.</summary>
    [Fact]
    public async Task An_entrys_size_and_checksum_come_before_its_bytes()
    {
        var bytes = await Zip([("a", "123456789"u8.ToArray())]);

        Assert.Equal(0, BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(6)));
        // The checksum that CRC-32 is known by
        Assert.Equal(0xCBF43926u, BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(14)));
        Assert.Equal(9u, BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(18)));
        Assert.Equal(9u, BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(22)));
    }

    /// <summary>The end's own count has 16 bits, and its largest value means that a zip64 one says how many.</summary>
    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(65_534)]
    [InlineData(65_535)]
    [InlineData(65_536)]
    public async Task Any_number_of_entries_can_be_read(int count)
    {
        var entries = Enumerable.Range(0, count).Select(i => ($"n{i}", Array.Empty<byte>())).ToArray();

        var bytes = await Zip(entries);

        Assert.Equal(StoredZip.Length(entries.Select(e => (e.Item1, 0L))), bytes.Length);
        using var zip = new ZipArchive(new MemoryStream(bytes));
        Assert.Equal(count, zip.Entries.Count);
        Assert.Equal(count > 0 ? $"n{count - 1}" : null, zip.Entries.LastOrDefault()?.FullName);
    }

    [Fact]
    public async Task One_that_was_not_finished_is_no_zip()
    {
        var output = new MemoryStream();
        var zip = new StoredZip(bytes => output.WriteAsync(bytes, Ct));
        await zip.Add("a", At, new MemoryStream([1, 2, 3]), 3, Ct);

        // An entry whose content is cut short isn't written as if it were whole
        await Assert.ThrowsAsync<EndOfStreamException>(() => zip.Add("b", At, new MemoryStream([1, 2, 3]), 4, Ct));

        Assert.Throws<InvalidDataException>(() => new ZipArchive(new MemoryStream(output.ToArray())));
    }

    [Fact]
    public void One_of_4_GB_is_refused_before_it_is_begun()
    {
        const long overhead = 22 + 30 + 46 + 2;
        Assert.Equal(uint.MaxValue - 1, StoredZip.Length([("a", uint.MaxValue - 1 - overhead)]));
        Assert.Throws<NotSupportedException>(() => StoredZip.Length([("a", uint.MaxValue - overhead)]));
    }

    private static async Task<byte[]> Zip((string Name, byte[] Bytes)[] entries)
    {
        var output = new MemoryStream();
        var zip = new StoredZip(bytes => output.WriteAsync(bytes, Ct));

        foreach (var (name, bytes) in entries)
            await zip.Add(name, At, new MemoryStream(bytes), bytes.Length, Ct);

        await zip.Finish();

        return output.ToArray();
    }
}
