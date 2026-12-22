using System.Text.Json.Serialization;

namespace Passel.Api.Items;

// The wire shapes of docs/api/openapi.yaml. They are kept apart from the stored document (ItemDocument), so the
// contract and the storage can change separately.

/// <summary>
///     An item as the API returns it: <c>Note</c>, <c>Link</c> or <c>File</c>, told apart by <c>kind</c>. The
///     properties come in the order of the contract's examples: <c>kind</c>, <c>id</c>, <c>createdAt</c>, then the
///     kind's own.
/// </summary>
[JsonPolymorphic(TypeDiscriminatorPropertyName = "kind")]
[JsonDerivedType(typeof(NoteResponse), "note")]
[JsonDerivedType(typeof(LinkResponse), "link")]
[JsonDerivedType(typeof(FileResponse), "file")]
public abstract record ItemResponse(
    [property: JsonPropertyOrder(-2)] string Id,
    [property: JsonPropertyOrder(-1)] DateTimeOffset CreatedAt);

public sealed record NoteResponse(string Id, DateTimeOffset CreatedAt, string Text) : ItemResponse(Id, CreatedAt);

/// <summary>A link. <see cref="Title" /> is always written, as <c>null</c> when there is none.</summary>
public sealed record LinkResponse(string Id, DateTimeOffset CreatedAt, string Url, string? Title)
    : ItemResponse(Id, CreatedAt);

/// <summary>A file: what it is, not its bytes, which <c>GET /api/items/{id}/file</c> answers with.</summary>
public sealed record FileResponse(string Id, DateTimeOffset CreatedAt, string Name, long Size, string MediaType)
    : ItemResponse(Id, CreatedAt);

/// <summary>One page of the feed, newest first. <see cref="NextCursor" /> is <c>null</c> on the last page.</summary>
public sealed record ItemPageResponse(IReadOnlyList<ItemResponse> Items, string? NextCursor);

/// <summary>What to send: a note, a link or a file, told apart by <c>kind</c>, which may come anywhere in the object.</summary>
[JsonPolymorphic(TypeDiscriminatorPropertyName = "kind")]
[JsonDerivedType(typeof(SendNoteRequest), "note")]
[JsonDerivedType(typeof(SendLinkRequest), "link")]
[JsonDerivedType(typeof(SendFileRequest), "file")]
public abstract record SendItemRequest;

public sealed record SendNoteRequest(string? Text) : SendItemRequest;

public sealed record SendLinkRequest(string? Url, string? Title) : SendItemRequest;

/// <summary>A file to send: the upload that holds its bytes, and its name.</summary>
public sealed record SendFileRequest(string? UploadId, string? Name) : SendItemRequest;

/// <summary>The <c>item-deleted</c> event's data.</summary>
public sealed record ItemDeletedEvent(string Id);
