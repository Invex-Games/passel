using System.Text.Json;
using System.Text.Json.Serialization;
using Marten;

namespace Passel.Api.Events;

/// <summary>
///     The PostgreSQL notification sent, inside the transaction that changes an item, on
///     <see cref="Channel" />. It carries ids only: a <c>NOTIFY</c> payload is limited to about 8,000 bytes, and a
///     note can be far longer, so the listener loads a created item itself.
/// </summary>
/// <remarks>
///     <see cref="AccountDeleted" /> is sent by the transaction that deletes an account, with
///     <see cref="Guid.Empty" /> as the item, so that every API instance ends that user's open streams. A build that
///     doesn't know a type ignores it. A build that doesn't know <c>s</c> ignores it too.
///     <para />
///     <see cref="SignedOut" /> is sent by the statement that deletes an installation (decision 0018): a device signed
///     out from another device, by its own sign-out, or by presenting a refresh token that was already rotated or expired,
///     with <see cref="Guid.Empty" /> as the item and the device's session id as <see cref="SessionId" />, so that every
///     API instance ends that device's open streams.
/// </remarks>
public sealed record ItemNotification(
    [property: JsonPropertyName("t")] string Type,
    [property: JsonPropertyName("u")] Guid UserId,
    [property: JsonPropertyName("i")] Guid ItemId,
    [property: JsonPropertyName("s")] Guid? SessionId = null)
{
    public const string Channel = "passel_items";
    public const string Created = "created";
    public const string Deleted = "deleted";
    public const string AccountDeleted = "account-deleted";
    public const string SignedOut = "signed-out";

    public string ToJson() => JsonSerializer.Serialize(this);

    public static ItemNotification? Parse(string payload)
    {
        try
        {
            return JsonSerializer.Deserialize<ItemNotification>(payload);
        }
        catch (JsonException)
        {
            return null;
        }
    }
}

public static class ItemNotificationSessionExtensions
{
    /// <summary>
    ///     Queues the notification in the session's transaction, so listeners hear of the change only once it is
    ///     committed, and never of one that was rolled back.
    /// </summary>
    public static void QueueNotification(this IDocumentSession session, ItemNotification notification) =>
        session.QueueSqlCommand("select pg_notify(?, ?)", ItemNotification.Channel, notification.ToJson());
}
