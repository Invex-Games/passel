using System.Buffers.Binary;
using System.IO.Hashing;
using System.Text;

namespace Passel.Api.Files;

/// <summary>
///     Writes a zip from front to back, with its entries stored as they are rather than compressed, so that its length
///     is known before its first byte.
/// </summary>
/// <remarks>
///     <para>
///         The framework's <c>ZipArchive</c> would do but for one thing: on a stream it can't go back in, it writes an
///         entry's size and checksum after its bytes. A reader that goes from front to back, such as Java's
///         <c>ZipInputStream</c>, can't tell where a stored entry ends then, and refuses the zip. Here both come first,
///         so each entry is read twice: once for its checksum and once to be written.
///     </para>
///     <para>
///         Only <see cref="Finish" /> writes the list of entries that a zip ends with, and only the caller calls it. A
///         zip that is given up has no such list, where disposing a <c>ZipArchive</c> would write one of what there is.
///     </para>
///     <para>
///         Names are UTF-8, and marked as that. A zip of 4 GB or more isn't supported: <see cref="Length" /> refuses it.
///     </para>
/// </remarks>
/// <param name="write">Writes the zip's next bytes, which are the writer's own buffer: they change once it is done.</param>
internal sealed class StoredZip(Func<ReadOnlyMemory<byte>, ValueTask> write)
{
    private const int LocalHeaderBytes = 30;
    private const int CentralHeaderBytes = 46;
    private const int EndBytes = 22;
    private const int Zip64EndBytes = 56;
    private const int Zip64LocatorBytes = 20;

    /// <summary>From this many entries on, the end's 16-bit count can't hold them, and a zip64 one goes before it.</summary>
    private const int Zip64Entries = ushort.MaxValue;

    /// <summary>The version of the format a reader needs: 2.0, which all of them have, or 4.5 for zip64.</summary>
    private const ushort Version = 20;
    private const ushort Zip64Version = 45;

    /// <summary>
    ///     With a version, what made the zip: Unix. An entry from FAT, which is 0, has its name read in an old code page by
    ///     Ubuntu's <c>unzip</c>, whatever the flags say.
    /// </summary>
    private const ushort Unix = 3 << 8;

    /// <summary>A file that its owner can write and everyone can read, as Unix has it: from there, no mode is no access.</summary>
    private const uint UnixMode = 0x81A4u << 16;

    /// <summary>The names and comments are UTF-8. Nothing else, as the sizes and the checksum are in the header.</summary>
    private const ushort Flags = 1 << 11;

    private readonly byte[] _buffer = new byte[FileStorage.BufferBytes];
    private readonly List<Entry> _entries = [];
    private long _position;

    private readonly record struct Entry(string Name, string Comment, uint Checksum, uint Size, uint Offset, uint Modified);

    /// <summary>How long the zip of these entries is, to the byte.</summary>
    /// <exception cref="NotSupportedException">4 GB or more.</exception>
    public static long Length(IEnumerable<(string Name, string Comment, long Size)> entries)
    {
        long length = EndBytes;
        var count = 0;

        foreach (var (name, comment, size) in entries)
        {
            length += LocalHeaderBytes + CentralHeaderBytes + 2 * Bytes(name) + Bytes(comment) + size;
            count++;
        }

        if (count >= Zip64Entries)
            length += Zip64EndBytes + Zip64LocatorBytes;

        return length < uint.MaxValue
            ? length
            : throw new NotSupportedException($"A zip of {length} bytes is too long to write");
    }

    /// <summary>Writes an entry.</summary>
    /// <param name="comment">
    ///     What the list at the zip's end says about the entry. Some programs show it when they list a zip, and none
    ///     extracts it.
    /// </param>
    /// <param name="modified">When the entry says it was last changed, in UTC, to two seconds.</param>
    /// <param name="content">Read twice, so it must be able to seek.</param>
    /// <exception cref="EndOfStreamException">The content is shorter than <paramref name="size" />.</exception>
    public async Task Add(string name, string comment, DateTimeOffset modified, Stream content, long size,
        CancellationToken cancellationToken)
    {
        var checksum = new Crc32();

        for (var left = size; left > 0;)
        {
            var part = await Read(content, left, cancellationToken);
            checksum.Append(part.Span);
            left -= part.Length;
        }

        var entry = new Entry(name, comment, checksum.GetCurrentHashAsUInt32(), checked((uint)size),
            checked((uint)_position), DosTime(modified));

        _entries.Add(entry);
        await Write(_buffer.AsMemory(0, LocalHeader(_buffer, entry)));
        content.Position = 0;

        for (var left = size; left > 0;)
        {
            var part = await Read(content, left, cancellationToken);
            await Write(part);
            left -= part.Length;
        }
    }

    /// <summary>Writes the list of the entries, which makes it a whole zip.</summary>
    public async Task Finish()
    {
        var start = _position;
        var filled = 0;

        foreach (var entry in _entries)
        {
            if (filled + CentralHeaderBytes + Bytes(entry.Name) + Bytes(entry.Comment) > _buffer.Length)
            {
                await Write(_buffer.AsMemory(0, filled));
                filled = 0;
            }

            filled += CentralHeader(_buffer.AsSpan(filled), entry);
        }

        await Write(_buffer.AsMemory(0, filled));
        await Write(_buffer.AsMemory(0, End(_buffer, start, _position)));
    }

    private async ValueTask<ReadOnlyMemory<byte>> Read(Stream content, long left, CancellationToken cancellationToken)
    {
        var part = _buffer.AsMemory(0, (int)Math.Min(left, _buffer.Length));
        var read = await content.ReadAsync(part, cancellationToken);

        return read > 0
            ? part[..read]
            : throw new EndOfStreamException("An entry ended before its size");
    }

    private async ValueTask Write(ReadOnlyMemory<byte> bytes)
    {
        await write(bytes);
        _position += bytes.Length;
    }

    /// <summary>How long a name or a comment is in the zip, which counts bytes and not characters.</summary>
    private static int Bytes(string text) => Encoding.UTF8.GetByteCount(text);

    private static int LocalHeader(Span<byte> to, Entry entry)
    {
        var header = new Fields(to);
        header.Add(0x04034b50u);
        header.Add(Version);
        AddCommon(ref header, entry);
        header.Add(entry.Name);

        return header.Length;
    }

    private static int CentralHeader(Span<byte> to, Entry entry)
    {
        var header = new Fields(to);
        header.Add(0x02014b50u);
        header.Add((ushort)(Unix | Version)); // Made by
        header.Add(Version);
        AddCommon(ref header, entry);
        header.Add(checked((ushort)Bytes(entry.Comment)));
        header.Add((ushort)0); // Disk
        header.Add((ushort)0); // Internal attributes
        header.Add(UnixMode); // External attributes
        header.Add(entry.Offset);
        header.Add(entry.Name);
        header.Add(entry.Comment);

        return header.Length;
    }

    /// <summary>What both of an entry's headers have, from the flags to the lengths of the name and the extra field.</summary>
    private static void AddCommon(ref Fields header, Entry entry)
    {
        header.Add(Flags);
        header.Add((ushort)0); // Method: stored
        header.Add(entry.Modified);
        header.Add(entry.Checksum);
        header.Add(entry.Size); // Compressed
        header.Add(entry.Size);
        header.Add(checked((ushort)Bytes(entry.Name)));
        header.Add((ushort)0); // Extra field
    }

    private int End(Span<byte> to, long start, long end)
    {
        var record = new Fields(to);

        if (_entries.Count >= Zip64Entries)
        {
            record.Add(0x06064b50u);
            record.Add((ulong)(Zip64EndBytes - 12)); // Its size after this field
            record.Add((ushort)(Unix | Zip64Version)); // Made by
            record.Add(Zip64Version);
            record.Add(0u); // This disk
            record.Add(0u); // The list's disk
            record.Add((ulong)_entries.Count);
            record.Add((ulong)_entries.Count);
            record.Add((ulong)(end - start));
            record.Add((ulong)start);

            record.Add(0x07064b50u);
            record.Add(0u); // The disk of the record above
            record.Add((ulong)end);
            record.Add(1u); // Disks
        }

        var count = (ushort)Math.Min(_entries.Count, ushort.MaxValue);
        record.Add(0x06054b50u);
        record.Add((ushort)0); // This disk
        record.Add((ushort)0); // The list's disk
        record.Add(count);
        record.Add(count);
        record.Add((uint)(end - start));
        record.Add((uint)start);
        record.Add((ushort)0); // Comment

        return record.Length;
    }

    /// <summary>The format's date and time, in one: years from 1980, and pairs of seconds.</summary>
    private static uint DosTime(DateTimeOffset at)
    {
        var utc = at.UtcDateTime;

        return (uint)((utc.Year - 1980) << 25 | utc.Month << 21 | utc.Day << 16 |
                      utc.Hour << 11 | utc.Minute << 5 | utc.Second / 2);
    }

    /// <summary>Little-endian fields, one after another.</summary>
    private ref struct Fields(Span<byte> to)
    {
        private readonly Span<byte> _to = to;

        public int Length { get; private set; }

        public void Add(ushort value)
        {
            BinaryPrimitives.WriteUInt16LittleEndian(_to[Length..], value);
            Length += sizeof(ushort);
        }

        public void Add(uint value)
        {
            BinaryPrimitives.WriteUInt32LittleEndian(_to[Length..], value);
            Length += sizeof(uint);
        }

        public void Add(ulong value)
        {
            BinaryPrimitives.WriteUInt64LittleEndian(_to[Length..], value);
            Length += sizeof(ulong);
        }

        public void Add(string value) => Length += Encoding.UTF8.GetBytes(value, _to[Length..]);
    }
}
