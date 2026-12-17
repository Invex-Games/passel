namespace Passel.Api.Ids;

/// <summary>
///     Makes version 7 <see cref="Guid" />s that strictly increase within this process, together with the
///     millisecond they were made in. <see cref="Guid.CreateVersion7(DateTimeOffset)" /> alone fills the bits after
///     the timestamp at random, so two Guids made in the same millisecond could sort either way.
/// </summary>
public sealed class IdGenerator(TimeProvider time)
{
    private readonly Lock _lock = new();
    private UInt128 _last;

    /// <summary>A new id, and the instant it was made, truncated to the millisecond the id holds.</summary>
    public (Guid Id, DateTimeOffset CreatedAt) Next()
    {
        var now = time.GetUtcNow();
        var createdAt = DateTimeOffset.FromUnixTimeMilliseconds(now.ToUnixTimeMilliseconds());
        var candidate = ToNumber(Guid.CreateVersion7(createdAt));

        lock (_lock)
        {
            if (candidate <= _last)
            {
                // Same millisecond (or the clock went back): step past the last id. The increment carries into the
                // variant bits only if the 62 random low bits start within a handful of their maximum, which is a
                // chance of about one in 2^58 per millisecond, and even then the ids still increase.
                candidate = _last + 1;
                createdAt = DateTimeOffset.FromUnixTimeMilliseconds((long)(candidate >> 80));
            }

            _last = candidate;
        }

        return (FromNumber(candidate), createdAt);
    }

    private static UInt128 ToNumber(Guid guid)
    {
        Span<byte> bytes = stackalloc byte[16];
        guid.TryWriteBytes(bytes, bigEndian: true, out _);

        return System.Buffers.Binary.BinaryPrimitives.ReadUInt128BigEndian(bytes);
    }

    private static Guid FromNumber(UInt128 number)
    {
        Span<byte> bytes = stackalloc byte[16];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt128BigEndian(bytes, number);

        return new(bytes, bigEndian: true);
    }
}
