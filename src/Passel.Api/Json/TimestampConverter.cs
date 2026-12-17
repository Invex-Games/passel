using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Passel.Api.Json;

/// <summary>
///     Writes an instant as the contract's timestamp: UTC, always with exactly three fractional digits and a
///     <c>Z</c>, as JavaScript's <c>toISOString</c> writes it. The default converter leaves the fraction out when it is
///     zero and writes an offset instead of <c>Z</c>.
/// </summary>
public sealed class TimestampConverter : JsonConverter<DateTimeOffset>
{
    private const string Format = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'";

    public override DateTimeOffset Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        DateTimeOffset.Parse(reader.GetString()!, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal);

    public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.UtcDateTime.ToString(Format, CultureInfo.InvariantCulture));
}
