namespace Passel.Api.Push;

/// <summary>
///     Something that became of an item, to tell the user's other devices about: whose item it is, the device that did
///     it, which isn't told, and the item's public id.
/// </summary>
public abstract record PushJob(Guid UserId, Guid? FromSessionId, string ItemId)
{
    public abstract PushPriority Priority { get; }

    /// <summary>
    ///     The message's <c>data</c>: all strings, as FCM requires. <c>deviceId</c> names the device it is for, so an app
    ///     that has since signed in again, perhaps to another account, drops a message meant for its earlier sign-in.
    /// </summary>
    public abstract Dictionary<string, string> Data(string deviceId);
}

/// <summary>The item was sent, so the app shows a notification that names its kind.</summary>
public sealed record ItemCreatedPush(Guid UserId, Guid? FromSessionId, string ItemId, string Kind)
    : PushJob(UserId, FromSessionId, ItemId)
{
    public override PushPriority Priority => PushPriority.High;

    public override Dictionary<string, string> Data(string deviceId) => new()
    {
        ["type"] = "item-created",
        ["itemId"] = ItemId,
        ["kind"] = Kind,
        ["deviceId"] = deviceId,
    };
}

/// <summary>
///     The item was deleted, so its notification leads to nothing. The message shows the user nothing, and FCM may lower
///     the priority of an app whose high-priority messages do that, new items' included, so it goes at normal priority. A
///     sleeping phone may get it only when it wakes, which is soon enough to take a notification away.
/// </summary>
public sealed record ItemDeletedPush(Guid UserId, Guid? FromSessionId, string ItemId)
    : PushJob(UserId, FromSessionId, ItemId)
{
    public override PushPriority Priority => PushPriority.Normal;

    /// <summary>No <c>kind</c>: the app has no use for it, so Google doesn't get it.</summary>
    public override Dictionary<string, string> Data(string deviceId) => new()
    {
        ["type"] = "item-deleted",
        ["itemId"] = ItemId,
        ["deviceId"] = deviceId,
    };
}
