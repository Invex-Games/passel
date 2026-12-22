using System.Security.Cryptography;
using System.Text;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Database;
using Weasel.Postgresql;
using Weasel.Postgresql.Tables;

namespace Passel.Api.Devices;

/// <summary>A device to push to: its installation, for cleaning up, its session id, which is its device id, and its FCM token.</summary>
public sealed record PushTarget(Guid InstallationId, Guid SessionId, string Token);

/// <summary>
///     The FCM tokens of the Android devices (decision 0018): at most one per installation, and each token on at most
///     one installation, of any user. A token is never returned by the API and never logged.
/// </summary>
/// <remarks>
///     <para>
///         The token is kept as it is, to send to, and unique by its SHA-256 rather than by itself: PostgreSQL's own log
///         quotes the key of a unique violation, and the hash is all it then can quote.
///     </para>
///     <para>
///         Both foreign keys cascade: signing a device out, by any route, deletes its token, and so does deleting the
///         account (<see cref="Users.AccountDeletion" />), with no change there.
///     </para>
/// </remarks>
public sealed partial class PushTokens(NpgsqlDataSource dataSource, TimeProvider time, ILogger<PushTokens> logger)
{
    public const string TableName = "push_token";

    internal const string Table = $"{PasselStore.SchemaName}.{TableName}";

    /// <summary>The longest token accepted. FCM's are about 160 characters; this leaves room for them to grow.</summary>
    public const int MaxTokenLength = 4096;

    /// <summary>The table, declared to Marten after the installations, which it refers to.</summary>
    public static Table Definition()
    {
        var table = new Table(new PostgresqlObjectName(PasselStore.SchemaName, TableName, SchemaUtils.IdentifierUsage.General));
        table.AddColumn<Guid>("installation_id").AsPrimaryKey()
            .ForeignKeyTo(new PostgresqlObjectName(PasselStore.SchemaName, Installations.TableName, SchemaUtils.IdentifierUsage.General),
                "id", $"{TableName}_installation_id_fkey", PasselStore.CascadeOnDelete);
        // The seam account deletion relies on (docs/database.md), though the installation's own key would do it
        table.AddColumn<Guid>("user_id").NotNull()
            .ForeignKeyTo(new PostgresqlObjectName(PasselStore.SchemaName, Installations.UserTableName, SchemaUtils.IdentifierUsage.General),
                "id", $"{TableName}_user_id_fkey", PasselStore.CascadeOnDelete);
        table.AddColumn("token", "text").NotNull();
        table.AddColumn("token_hash", "bytea").NotNull();
        table.AddColumn("updated_at", "timestamp with time zone").NotNull();
        table.Indexes.Add(new IndexDefinition($"{TableName}_idx_token_hash") { Columns = ["token_hash"], IsUnique = true });
        table.Indexes.Add(new IndexDefinition($"{TableName}_idx_user_id") { Columns = ["user_id"] });

        return table;
    }

    /// <summary>
    ///     Sets the FCM token of the caller's installation, replacing any it had, and takes the token from any other
    ///     installation that had it: the same phone signed in to another account, or signed in again without signing
    ///     out. False when the installation is gone.
    /// </summary>
    public async Task<bool> Set(Guid sessionId, Guid userId, string token, CancellationToken cancellationToken)
    {
        var hash = Hash(token);
        var now = time.GetUtcNow();

        // Two installations setting the same token at once can both pass the delete; the loser's insert then breaks
        // the unique index, and trying again finds the winner's row and takes the token from it
        for (var attempt = 1; ; attempt++)
        {
            await using var batch = dataSource.CreateBatch();

            // The user's row first, as deleting the account takes it, before the installation is locked: otherwise the
            // deletion's cascade could wait on the installation while this waits on the user's row, a deadlock
            batch.BatchCommands.Add(Installations.Command(
                $"select from {PasselStore.SchemaName}.{Installations.UserTableName} where id = $1 for key share", userId));

            // Only an installation that is still signed in takes the token, and it is locked until the batch commits,
            // so signing it out meanwhile waits for the insert rather than leaving the token deleted and not set
            batch.BatchCommands.Add(Installations.Command(
                $"""
                 with caller as (
                     select id from {Installations.Table}
                     where session_id = $2 and user_id = $3 and expires_at > $4
                     for share)
                 delete from {Table} where token_hash = $1 and installation_id <> (select id from caller)
                 """,
                hash, sessionId, userId, now));

            batch.BatchCommands.Add(Installations.Command(
                $"""
                 insert into {Table} (installation_id, user_id, token, token_hash, updated_at)
                 select id, user_id, $3, $4, $5 from {Installations.Table}
                 where session_id = $1 and user_id = $2 and expires_at > $5
                 on conflict (installation_id) do update
                 set token = excluded.token, token_hash = excluded.token_hash, updated_at = excluded.updated_at
                 """,
                sessionId, userId, token, hash, now));

            try
            {
                await batch.ExecuteNonQueryAsync(cancellationToken);

                // The insert's count: none when the installation is gone
                return batch.BatchCommands[2].RecordsAffected > 0;
            }
            catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.UniqueViolation && attempt < 3)
            {
                // Another installation took the token meanwhile: take it back from it
            }
            // The installation was deleted between the select and the insert
            catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ForeignKeyViolation)
            {
                return false;
            }
        }
    }

    /// <summary>Clears the FCM token of the caller's installation, if it has one.</summary>
    public async Task Clear(Guid sessionId, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"delete from {Table} where installation_id = (select id from {Installations.Table} where session_id = $1)");

        Installations.AddParameters(command.Parameters, sessionId);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    /// <summary>
    ///     Where a push about the user's items goes: every installation of the user with a token, that hasn't expired,
    ///     but the one that sent or deleted the item, if it was an installation that did.
    /// </summary>
    public async Task<List<PushTarget>> Targets(Guid userId, Guid? exceptSessionId, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"""
             select p.installation_id, i.session_id, p.token from {Table} p join {Installations.Table} i on i.id = p.installation_id
             where p.user_id = $1 and i.expires_at > $2 and i.session_id is distinct from $3
             """);

        Installations.AddParameters(command.Parameters, userId, time.GetUtcNow());
        command.Parameters.Add(new NpgsqlParameter<Guid?> { TypedValue = exceptSessionId, NpgsqlDbType = NpgsqlTypes.NpgsqlDbType.Uuid });

        var targets = new List<PushTarget>();

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);

        while (await reader.ReadAsync(cancellationToken))
            targets.Add(new(reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2)));

        return targets;
    }

    /// <summary>
    ///     Deletes a token FCM said is no longer valid, unless the installation has set another one since it was
    ///     read.
    /// </summary>
    public async Task Remove(PushTarget target, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"delete from {Table} where installation_id = $1 and token_hash = $2");

        Installations.AddParameters(command.Parameters, target.InstallationId, Hash(target.Token));

        if (await command.ExecuteNonQueryAsync(cancellationToken) > 0)
            LogRemoved(Installations.LogName(target.InstallationId));
    }

    private static byte[] Hash(string token) => SHA256.HashData(Encoding.UTF8.GetBytes(token));

    [LoggerMessage(LogLevel.Information,
        "Removed the push token of installation {Installation}: FCM said it is no longer registered")]
    private partial void LogRemoved(string installation);
}
