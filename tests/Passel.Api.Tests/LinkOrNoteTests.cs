using System.Text.Json;
using Passel.Api.Items;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     The clients' shared link-or-note cases (<c>docs/api/fixtures/compose/link-or-note.json</c>): every text they send
///     as a link has a URL the API's send validation accepts, so none of them is refused with a 400.
/// </summary>
public sealed class LinkOrNoteTests
{
    private const string Cases = "compose/link-or-note.json";

    public static TheoryData<string, string> Links()
    {
        var links = new TheoryData<string, string>();
        foreach (var link in Fixtures.Json(Cases).GetProperty("links").EnumerateArray())
            links.Add(link.GetProperty("name").GetString()!, link.GetProperty("url").GetString()!);
        return links;
    }

    [Fact]
    public void ReadsTheSharedLinks() => Assert.NotEmpty(Links());

    [Theory]
    [MemberData(nameof(Links))]
    public void AcceptsEveryLinkTheClientsSend(string name, string url)
    {
        var errors = SendItemValidation.Validate(new SendLinkRequest(url, Title: null));

        Assert.True(errors.Count == 0,
            $"{name} ({JsonSerializer.Serialize(url)}): {string.Join("; ", errors.SelectMany(e => e.Value))}");
    }
}
