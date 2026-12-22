using System.Globalization;
using Microsoft.Extensions.Options;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Files;

namespace Passel.Api.Items;

/// <summary>The <c>Items</c> configuration section.</summary>
public sealed class ItemOptions
{
    public const string SectionName = "Items";

    /// <summary>How many items one user may keep, links, notes and files together: 10,000 (decision 0020).</summary>
    public int MaxPerUser { get; set; } = 10_000;
}

/// <summary>Whether a user may be given one more item.</summary>
public enum ItemRoom
{
    Free,

    /// <summary>The user has <see cref="ItemOptions.MaxPerUser" /> items, or more.</summary>
    Full,

    /// <summary>The account was deleted since the request was authenticated.</summary>
    AccountGone,
}

/// <summary>
///     The most items a user may keep (decision 0020). At the limit a send is refused until the user deletes something:
///     nothing is ever deleted to make room.
/// </summary>
public sealed class ItemLimit(NpgsqlDataSource dataSource, IOptions<ItemOptions> options)
{
    /// <summary>The user has as many items as they may keep: 409, since deleting one makes room.</summary>
    public const string ProblemType = "https://passel.link/problems/too-many-items";

    // An index on user_id has all it needs. No further than the limit, for a user who has more than that
    private const string CountSql =
        $"select count(*) from (select from {StoredFiles.ItemTable} where user_id = $1 limit $2) as item";

    private readonly int _max = options.Value.MaxPerUser;

    /// <summary>
    ///     Whether the user is at the limit now. Only a look, to refuse an upload whose send would be refused: a send
    ///     decides with <see cref="Lock" />.
    /// </summary>
    public async Task<bool> IsReached(Guid userId, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(CountSql);
        Installations.AddParameters(command.Parameters, userId, _max);

        return (long)(await command.ExecuteScalarAsync(cancellationToken))! >= _max;
    }

    /// <summary>
    ///     Whether the user has room for one more item, which stays true until the transaction ends: the user's row is
    ///     locked, so the user's other sends wait for this one, and so does deleting the account.
    /// </summary>
    /// <remarks>
    ///     A transaction takes this lock before any other, as recording an upload and deleting the account take theirs on
    ///     the same row first, so none of them can deadlock with it. The count is a statement of its own, after the lock:
    ///     in one statement with it, it wouldn't see the item of a send that this one waited for. Deleting an item doesn't
    ///     take the lock, since it only makes room.
    /// </remarks>
    public async Task<ItemRoom> Lock(Guid userId, NpgsqlTransaction transaction, CancellationToken cancellationToken)
    {
        await using var batch = new NpgsqlBatch(transaction.Connection, transaction);

        batch.BatchCommands.Add(Installations.Command(
            $"select 1 from {StoredFiles.UserTable} where id = $1 for no key update", userId));
        batch.BatchCommands.Add(Installations.Command(CountSql, userId, _max));

        await using var reader = await batch.ExecuteReaderAsync(cancellationToken);

        if (!await reader.ReadAsync(cancellationToken))
            return ItemRoom.AccountGone;

        await reader.NextResultAsync(cancellationToken);
        await reader.ReadAsync(cancellationToken);

        return reader.GetInt64(0) < _max ? ItemRoom.Free : ItemRoom.Full;
    }

    /// <summary>
    ///     The answer to a send or an upload at the limit. Clients show the detail as it is, after "Couldn't send: " or
    ///     "Not sent: ".
    /// </summary>
    public IResult Problem() =>
        TypedResults.Problem(statusCode: StatusCodes.Status409Conflict, type: ProblemType,
            title: "You have reached the item limit",
            detail: $"You can keep at most {_max.ToString("N0", CultureInfo.InvariantCulture)} items in Passel. " +
                    "Delete something to make room for this one.");
}
