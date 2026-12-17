using System.Buffers.Binary;
using Sqids;

namespace Passel.Api.Ids;

/// <summary>The <c>Ids</c> configuration section.</summary>
public sealed class IdOptions
{
    public const string SectionName = "Ids";

    /// <summary>
    ///     The Sqids alphabet: the 62 characters <c>0-9</c>, <c>A-Z</c> and <c>a-z</c>, each once, in a secret order.
    ///     Development has a default in <c>appsettings.Development.json</c>; every other environment must set it.
    /// </summary>
    public string? Alphabet { get; set; }
}

/// <summary>
///     Turns the version 7 <see cref="Guid" />s the database keys on into the opaque public ids of the contract, and
///     back. A Guid is encoded as its two big-endian halves.
/// </summary>
public sealed class PublicIds
{
    private const string Characters = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

    /// <summary>The longest id the contract allows.</summary>
    private const int MaxLength = 32;

    private readonly SqidsEncoder<ulong> _encoder;

    public PublicIds(string alphabet)
    {
        if (alphabet.Length != Characters.Length ||
            alphabet.Distinct().Count() != Characters.Length ||
            alphabet.Any(c => !Characters.Contains(c)))
            throw new ArgumentException(
                $"The id alphabet must hold each of the {Characters.Length} characters 0-9, A-Z and a-z once",
                nameof(alphabet));

        // No blocklist: an id that encodes a Guid must always round-trip, and nobody reads these
        _encoder = new(new()
        {
            Alphabet = alphabet,
            BlockList = [],
        });
    }

    public string Encode(Guid id)
    {
        Span<byte> bytes = stackalloc byte[16];
        id.TryWriteBytes(bytes, bigEndian: true, out _);

        return _encoder.Encode(BinaryPrimitives.ReadUInt64BigEndian(bytes),
            BinaryPrimitives.ReadUInt64BigEndian(bytes[8..]));
    }

    /// <summary>
    ///     Decodes a public id, or returns false when it isn't the canonical encoding of a Guid. Sqids decodes some
    ///     strings that it would never produce, so the id is encoded again and compared.
    /// </summary>
    public bool TryDecode(string? publicId, out Guid id)
    {
        id = Guid.Empty;

        if (publicId is null || publicId.Length is 0 or > MaxLength || publicId.Any(c => !char.IsAsciiLetterOrDigit(c)))
            return false;

        IReadOnlyList<ulong> numbers;

        try
        {
            numbers = _encoder.Decode(publicId);
        }
        catch (Exception ex) when (ex is ArgumentException or OverflowException)
        {
            return false;
        }

        if (numbers.Count != 2)
            return false;

        Span<byte> bytes = stackalloc byte[16];
        BinaryPrimitives.WriteUInt64BigEndian(bytes, numbers[0]);
        BinaryPrimitives.WriteUInt64BigEndian(bytes[8..], numbers[1]);
        var candidate = new Guid(bytes, bigEndian: true);

        if (Encode(candidate) != publicId)
            return false;

        id = candidate;

        return true;
    }
}
