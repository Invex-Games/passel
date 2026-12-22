using Microsoft.Extensions.Options;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Database;
using Weasel.Postgresql;
using Weasel.Postgresql.Tables;

namespace Passel.Api.Files;

/// <summary>A finished upload: its id, its size, and the type its bytes say it is.</summary>
public sealed record StoredFile(Guid Id, long Size, string MediaType);

/// <summary>A file that was sent: its id, its item's, the name it was sent with, its size, and when it was uploaded.</summary>
public readonly record struct SentFile(Guid Id, Guid ItemId, string Name, long Size, DateTimeOffset CreatedAt);

/// <summary>What became of a finished upload.</summary>
public enum AddOutcome
{
    Added,

    /// <summary>The user's files would add up to more than the quota.</summary>
    QuotaFull,

    /// <summary>The account was deleted while the upload ran.</summary>
    AccountGone,
}

/// <summary>
///     The record of every finished upload (decision 0019), sent or not: what a user's quota is counted from. An upload
///     gets its item when it is sent, and is deleted if it never is.
/// </summary>
/// <remarks>
///     Both foreign keys cascade: deleting the item deletes its file's row, whichever release does it, and so does
///     deleting the account. The bytes are outside PostgreSQL (<see cref="FileStorage" />) and are deleted after the
///     commit; any left behind are deleted by <see cref="FileSweeper" />, since they have no row.
/// </remarks>
public sealed class StoredFiles(NpgsqlDataSource dataSource, IOptions<FileStoreOptions> options, TimeProvider time)
{
    public const string TableName = "file";

    internal const string Table = $"{PasselStore.SchemaName}.{TableName}";

    /// <summary>Marten's table for <see cref="Items.ItemDocument" />, whose alias is <c>item</c>.</summary>
    private const string ItemTableName = "mt_doc_item";

    private const string ItemTable = $"{PasselStore.SchemaName}.{ItemTableName}";

    private const string UserTable = $"{PasselStore.SchemaName}.{Installations.UserTableName}";

    private readonly long _quota = options.Value.MaxUserBytes;

    /// <summary>The table, declared to Marten after the items, which it refers to.</summary>
    public static Table Definition()
    {
        var table = new Table(new PostgresqlObjectName(PasselStore.SchemaName, TableName, SchemaUtils.IdentifierUsage.General));
        table.AddColumn<Guid>("id").AsPrimaryKey();
        table.AddColumn<Guid>("user_id").NotNull()
            .ForeignKeyTo(new PostgresqlObjectName(PasselStore.SchemaName, Installations.UserTableName, SchemaUtils.IdentifierUsage.General),
                "id", $"{TableName}_user_id_fkey", PasselStore.CascadeOnDelete);
        // Null until the upload is sent
        table.AddColumn<Guid>("item_id")
            .ForeignKeyTo(new PostgresqlObjectName(PasselStore.SchemaName, ItemTableName, SchemaUtils.IdentifierUsage.General),
                "id", $"{TableName}_item_id_fkey", PasselStore.CascadeOnDelete);
        table.AddColumn("size", "bigint").NotNull();
        table.AddColumn("media_type", "text").NotNull();
        table.AddColumn("created_at", "timestamp with time zone").NotNull();
        table.Indexes.Add(new IndexDefinition($"{TableName}_idx_user_id") { Columns = ["user_id"] });
        table.Indexes.Add(new IndexDefinition($"{TableName}_idx_item_id") { Columns = ["item_id"], IsUnique = true });

        return table;
    }

    /// <summary>What the user's files add up to, the uploads not sent yet included.</summary>
    public async Task<long> Used(Guid userId, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"select coalesce(sum(size), 0)::bigint from {Table} where user_id = $1");

        Installations.AddParameters(command.Parameters, userId);

        return (long)(await command.ExecuteScalarAsync(cancellationToken))!;
    }

    /// <summary>The user's files that were sent, newest first, as the feed has them. Not the uploads that wait to be.</summary>
    public async Task<List<SentFile>> Sent(Guid userId, CancellationToken cancellationToken)
    {
        // The name is in the item only, in Marten's JSON. An item is never without its row, nor a file item without a name
        await using var command = dataSource.CreateCommand(
            $"""
             select f.id, f.item_id, i.data ->> '{nameof(Items.ItemDocument.Name)}', f.size, f.created_at
             from {Table} f join {ItemTable} i on i.id = f.item_id
             where f.user_id = $1
             order by f.item_id desc
             """);

        Installations.AddParameters(command.Parameters, userId);

        var sent = new List<SentFile>();

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);

        while (await reader.ReadAsync(cancellationToken))
            sent.Add(new(reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2), reader.GetInt64(3),
                reader.GetFieldValue<DateTimeOffset>(4)));

        return sent;
    }

    /// <summary>Records a finished upload, if it fits in the user's quota.</summary>
    /// <remarks>
    ///     The batch is one transaction, which holds the lock of its first statement until the insert commits.
    ///     Not cancellable: the caller deletes the bytes of an upload that wasn't recorded, so it must know. A user's
    ///     uploads queue on the user's row, so each sees what the ones before it took, and two can't both take the
    ///     last of the quota.
    /// </remarks>
    public async Task<AddOutcome> Add(Guid userId, StoredFile file)
    {
        await using var batch = dataSource.CreateBatch();

        batch.BatchCommands.Add(Installations.Command($"select from {UserTable} where id = $1 for no key update", userId));

        batch.BatchCommands.Add(Installations.Command(
            $"""
             insert into {Table} (id, user_id, size, media_type, created_at)
             select $1, $2, $3, $4, $5
             where (select coalesce(sum(size), 0) from {Table} where user_id = $2) + $3 <= $6
             """,
            file.Id, userId, file.Size, file.MediaType, time.GetUtcNow(), _quota));

        try
        {
            await batch.ExecuteNonQueryAsync(CancellationToken.None);
        }
        catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ForeignKeyViolation)
        {
            return AddOutcome.AccountGone;
        }

        return batch.BatchCommands[1].RecordsAffected > 0 ? AddOutcome.Added : AddOutcome.QuotaFull;
    }

    /// <summary>
    ///     The user's upload, if it is there and wasn't sent, locked until the transaction ends so that neither another
    ///     send nor the sweep takes it.
    /// </summary>
    /// <remarks>
    ///     The user's row first, as deleting the account takes it: otherwise the deletion's cascade could wait on the
    ///     upload while the item's insert here waits on the user's row, a deadlock.
    /// </remarks>
    public static async Task<StoredFile?> LockUnsent(Guid id, Guid userId, NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using (var user = new NpgsqlCommand($"select from {UserTable} where id = $1 for key share",
                         transaction.Connection, transaction))
        {
            Installations.AddParameters(user.Parameters, userId);
            await user.ExecuteNonQueryAsync(cancellationToken);
        }

        await using var command = new NpgsqlCommand(
            $"select size, media_type from {Table} where id = $1 and user_id = $2 and item_id is null for update",
            transaction.Connection, transaction);

        Installations.AddParameters(command.Parameters, id, userId);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);

        return await reader.ReadAsync(cancellationToken)
            ? new(id, reader.GetInt64(0), reader.GetString(1))
            : null;
    }

    /// <summary>Gives a locked upload its item, which the transaction has inserted.</summary>
    public static async Task SetItem(Guid id, Guid itemId, NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand($"update {Table} set item_id = $2 where id = $1",
            transaction.Connection, transaction);

        Installations.AddParameters(command.Parameters, id, itemId);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    /// <summary>
    ///     Every file of the user, whose row is locked until the transaction ends so that no upload is recorded for
    ///     it meanwhile.
    /// </summary>
    public static async Task<List<Guid>> LockUser(Guid userId, NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using (var command = new NpgsqlCommand($"select from {UserTable} where id = $1 for update",
                         transaction.Connection, transaction))
        {
            Installations.AddParameters(command.Parameters, userId);
            await command.ExecuteNonQueryAsync(cancellationToken);
        }

        await using var files = new NpgsqlCommand($"select id from {Table} where user_id = $1", transaction.Connection,
            transaction);

        Installations.AddParameters(files.Parameters, userId);

        return await ReadIds(files, cancellationToken);
    }

    /// <summary>Deletes the uploads recorded before <paramref name="cutoff" /> and never sent, and returns them.</summary>
    public async Task<List<Guid>> DeleteUnsent(DateTimeOffset cutoff, CancellationToken cancellationToken)
    {
        List<Guid> unsent;

        await using (var select = dataSource.CreateCommand(
                         $"select id from {Table} where item_id is null and created_at < $1"))
        {
            Installations.AddParameters(select.Parameters, cutoff);
            unsent = await ReadIds(select, cancellationToken);
        }

        var deleted = new List<Guid>();

        // One at a time: a statement that locked several could deadlock with an account's deletion. One sent since it
        // was selected stays
        foreach (var id in unsent)
        {
            await using var delete = dataSource.CreateCommand($"delete from {Table} where id = $1 and item_id is null");
            Installations.AddParameters(delete.Parameters, id);

            if (await delete.ExecuteNonQueryAsync(cancellationToken) > 0)
                deleted.Add(id);
        }

        return deleted;
    }

    /// <summary>Those of <paramref name="ids" /> that have a row.</summary>
    public async Task<HashSet<Guid>> Existing(Guid[] ids, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand($"select id from {Table} where id = any($1)");
        command.Parameters.Add(new() { Value = ids });

        return [.. await ReadIds(command, cancellationToken)];
    }

    private static async Task<List<Guid>> ReadIds(NpgsqlCommand command, CancellationToken cancellationToken)
    {
        var ids = new List<Guid>();

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);

        while (await reader.ReadAsync(cancellationToken))
            ids.Add(reader.GetGuid(0));

        return ids;
    }
}
