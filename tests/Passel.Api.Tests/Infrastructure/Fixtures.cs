using System.Text.Json;
using System.Text.RegularExpressions;

namespace Passel.Api.Tests.Infrastructure;

/// <summary>
///     Reads the contract's fixtures in <c>docs/api/fixtures</c>, copied next to the tests, and checks responses
///     against them as <c>docs/api/fixtures/README.md</c> describes.
/// </summary>
internal static partial class Fixtures
{
    public static string Path(string name) =>
        System.IO.Path.Combine(AppContext.BaseDirectory, "fixtures", name.Replace('/', System.IO.Path.DirectorySeparatorChar));

    public static string Text(string name) => File.ReadAllText(Path(name));

    public static JsonElement Json(string name) => JsonDocument.Parse(Text(name)).RootElement.Clone();

    /// <summary>
    ///     Asserts that <paramref name="actual" /> matches the fixture: the same properties, recursively, with the same
    ///     JSON types and values, except for values the server makes, which must match the contract's patterns.
    /// </summary>
    /// <param name="except">Properties whose values are compared by type only.</param>
    public static void AssertMatches(string name, JsonElement actual, params string[] except) =>
        AssertMatches(Json(name), actual, "$", except);

    public static void AssertMatches(JsonElement expected, JsonElement actual, string path, string[] except)
    {
        Assert.True(expected.ValueKind == actual.ValueKind,
            $"{path}: expected {expected.ValueKind}, got {actual.ValueKind} ({actual.GetRawText()})");

        switch (expected.ValueKind)
        {
            case JsonValueKind.Object:
                var expectedNames = expected.EnumerateObject().Select(p => p.Name).Order().ToList();
                var actualNames = actual.EnumerateObject().Select(p => p.Name).Order().ToList();

                Assert.True(expectedNames.SequenceEqual(actualNames),
                    $"{path}: expected properties [{string.Join(", ", expectedNames)}], got [{string.Join(", ", actualNames)}]");

                foreach (var property in expected.EnumerateObject())
                    AssertProperty(property.Name, property.Value, actual.GetProperty(property.Name),
                        $"{path}.{property.Name}", except);

                break;

            case JsonValueKind.Array:
                Assert.True(expected.GetArrayLength() == actual.GetArrayLength(),
                    $"{path}: expected {expected.GetArrayLength()} entries, got {actual.GetArrayLength()}");

                var i = 0;

                foreach (var (e, a) in expected.EnumerateArray().Zip(actual.EnumerateArray()))
                    AssertMatches(e, a, $"{path}[{i++}]", except);

                break;

            default:
                Assert.True(JsonElement.DeepEquals(expected, actual),
                    $"{path}: expected {expected.GetRawText()}, got {actual.GetRawText()}");

                break;
        }
    }

    private static void AssertProperty(string name, JsonElement expected, JsonElement actual, string path,
        string[] except)
    {
        switch (name)
        {
            case "id" when expected.ValueKind == JsonValueKind.String:
                AssertPattern(IdPattern(), actual, path);

                return;

            case "createdAt" or "signedInAt" or "lastSeenAt":
                AssertPattern(TimestampPattern(), actual, path);

                return;

            case "traceId":
                Assert.Equal(JsonValueKind.String, actual.ValueKind);

                return;

            case "nextCursor" when expected.ValueKind == JsonValueKind.String:
                AssertPattern(CursorPattern(), actual, path);

                return;

            // Messages are for people: only the keys must match
            case "errors" when expected.ValueKind == JsonValueKind.Object:
                Assert.Equal(JsonValueKind.Object, actual.ValueKind);

                Assert.Equal(expected.EnumerateObject().Select(p => p.Name).Order(),
                    actual.EnumerateObject().Select(p => p.Name).Order());

                return;
        }

        if (except.Contains(name))
        {
            Assert.True(expected.ValueKind == actual.ValueKind, $"{path}: expected {expected.ValueKind}");

            return;
        }

        AssertMatches(expected, actual, path, except);
    }

    private static void AssertPattern(Regex pattern, JsonElement actual, string path)
    {
        Assert.True(actual.ValueKind == JsonValueKind.String, $"{path}: expected a string, got {actual.ValueKind}");
        Assert.True(pattern.IsMatch(actual.GetString()!), $"{path}: {actual.GetString()} doesn't match {pattern}");
    }

    // The patterns in docs/api/openapi.yaml
    [GeneratedRegex(@"\A[0-9A-Za-z]{1,32}\z")]
    public static partial Regex IdPattern();

    [GeneratedRegex(@"\A[0-9A-Za-z_-]{1,128}\z")]
    public static partial Regex CursorPattern();

    [GeneratedRegex(@"\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z")]
    public static partial Regex TimestampPattern();
}
