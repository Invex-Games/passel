using Passel.Api.Ids;

namespace Passel.Api.Items;

/// <summary>The kinds of item. Stored as their names, which are also the contract's <c>kind</c> values.</summary>
public static class ItemKinds
{
    public const string Note = "note";
    public const string Link = "link";
    public const string File = "file";
}

/// <summary>
///     An item as Marten stores it: one document type for every kind, keyed by a version 7 Guid so the key sorts in
///     creation order. The feed reads it through the duplicated <c>user_id</c> column and its index on
///     <c>(user_id, id)</c>.
/// </summary>
public sealed class ItemDocument
{
    public Guid Id { get; set; }

    public Guid UserId { get; set; }

    public string Kind { get; set; } = "";

    public DateTimeOffset CreatedAt { get; set; }

    /// <summary>A note's text, exactly as sent.</summary>
    public string? Text { get; set; }

    /// <summary>A link's URL, exactly as sent.</summary>
    public string? Url { get; set; }

    /// <summary>A link's title, exactly as sent, or null.</summary>
    public string? Title { get; set; }

    /// <summary>A file's name, exactly as sent.</summary>
    public string? Name { get; set; }

    /// <summary>A file's size in bytes.</summary>
    public long? Size { get; set; }

    /// <summary>A file's type, told from its bytes (<see cref="Files.MediaTypes" />).</summary>
    public string? MediaType { get; set; }

    /// <summary>
    ///     The id a file's bytes are stored under (<see cref="Files.FileStorage" />), which is the upload's, not the
    ///     item's.
    /// </summary>
    public Guid? FileId { get; set; }

    /// <summary>The item's wire shape, or null for a kind this version doesn't know.</summary>
    public ItemResponse? ToResponse(PublicIds ids) =>
        Kind switch
        {
            ItemKinds.Note => new NoteResponse(ids.Encode(Id), CreatedAt, Text!),
            ItemKinds.Link => new LinkResponse(ids.Encode(Id), CreatedAt, Url!, Title),
            ItemKinds.File => new FileResponse(ids.Encode(Id), CreatedAt, Name!, Size!.Value, MediaType!),
            _ => null,
        };
}
