using System.Buffers.Text;
using System.Security.Cryptography;
using Npgsql;
using NpgsqlTypes;
using Passel.Api.Database;
using Passel.Api.Events;
using Weasel.Postgresql;
using Weasel.Postgresql.Tables;

namespace Passel.Api.Auth;

/// <summary>What a refresh token gave: its user, its installation's session id, and the refresh token that replaces it.</summary>
public sealed record Rotated(Guid UserId, Guid SessionId, string RefreshToken);

/// <summary>
///     Installations and their refresh tokens (decision 0017): one refresh token per installation, rotated on every
///     use, expiring after <see cref="AuthOptions.RefreshTokenLifetime" /> unused. Presenting one that was already
///     rotated deletes the installation, which signs that device out.
/// </summary>
/// <remarks>
///     <para>
///         A refresh token is <c>&lt;installation id&gt;.&lt;secret&gt;</c>: the installation's Guid in hex, and 32 random
///         bytes in base64url. Only the SHA-256 of the secret is stored. Since the installation id comes only inside its
///         own refresh tokens, a token that names an installation but carries anything other than its current secret
///         is taken as a reused one.
///     </para>
///     <para>
///         Access tokens name the installation by a second random id, its session id, never by the installation id:
///         an access token can be read by whoever holds it, and the installation id alone is enough to sign the
///         installation out.
///     </para>
///     <para>
///         A plain table rather than a Marten document, so that rotating is one conditional <c>UPDATE</c>: two refreshes
///         racing with the same token can't both win, and the loser is a reuse, without the optimistic-concurrency
///         error Marten logs (AGENTS.md).
///     </para>
/// </remarks>
public sealed partial class Installations(
    NpgsqlDataSource dataSource,
    TimeProvider time,
    TimeSpan lifetime,
    ILogger<Installations> logger)
{
    public const string TableName = "installation";

    /// <summary>The table, qualified by its schema.</summary>
    internal const string Table = $"{PasselStore.SchemaName}.{TableName}";

    /// <summary>Marten's table for <see cref="Users.UserDocument" />, whose alias is <c>user</c>.</summary>
    internal const string UserTableName = "mt_doc_user";

    private const int SecretBytes = 32;

    /// <summary>The table, declared to Marten so that <c>db-migrate</c>, the startup check and the baseline see it.</summary>
    public static Table Definition()
    {
        var table = new Table(new PostgresqlObjectName(PasselStore.SchemaName, TableName, SchemaUtils.IdentifierUsage.General));
        table.AddColumn<Guid>("id").AsPrimaryKey();
        table.AddColumn<Guid>("session_id").NotNull();
        // Deleting the user deletes its installations, and with them its refresh-token hashes, in the same statement;
        // an installation can't be created for a user that is already gone
        table.AddColumn<Guid>("user_id").NotNull()
            .ForeignKeyTo(new PostgresqlObjectName(PasselStore.SchemaName, UserTableName, SchemaUtils.IdentifierUsage.General),
                "id", $"{TableName}_user_id_fkey", PasselStore.CascadeOnDelete);
        table.AddColumn("token_hash", "bytea").NotNull();
        table.AddColumn("created_at", "timestamp with time zone").NotNull();
        table.AddColumn("last_used_at", "timestamp with time zone").NotNull();
        table.AddColumn("expires_at", "timestamp with time zone").NotNull();
        // What the device calls itself, and which client it is (PUT /api/devices/current). Null until it says: a
        // rollback's build, or a client from before devices, never does
        table.AddColumn("name", "text");
        table.AddColumn("kind", "text");
        table.Indexes.Add(new IndexDefinition($"{TableName}_idx_session_id") { Columns = ["session_id"], IsUnique = true });
        table.Indexes.Add(new IndexDefinition($"{TableName}_idx_user_id") { Columns = ["user_id"] });

        return table;
    }

    /// <summary>
    ///     A new installation for the user: its session id, for access tokens, and its first refresh token. Drops the
    ///     user's expired ones. Null when the user no longer exists: its account was deleted after it was looked up.
    /// </summary>
    public async Task<(Guid SessionId, string RefreshToken)?> Create(Guid userId, CancellationToken cancellationToken)
    {
        // Random, not version 7: the id is half the refresh token and alone enough to sign the installation out, so
        // it mustn't be guessable from a neighbour's
        var id = Guid.NewGuid();
        var sessionId = Guid.NewGuid();
        var createdAt = time.GetUtcNow();
        var (token, hash) = NewToken(id);

        await using var batch = dataSource.CreateBatch();

        // The user's row first, as deleting the account takes it, before either touches an installation: otherwise
        // this could lock an expired installation that the deletion's cascade then waits on, while it waits on the
        // user's row, and one of the two would fail as a deadlock
        batch.BatchCommands.Add(Command($"select from {PasselStore.SchemaName}.{UserTableName} where id = $1 for key share",
            userId));

        batch.BatchCommands.Add(Command($"delete from {Table} where user_id = $1 and expires_at <= $2",
            userId, createdAt));

        batch.BatchCommands.Add(Command(
            $"insert into {Table} (id, session_id, user_id, token_hash, created_at, last_used_at, expires_at) values ($1, $2, $3, $4, $5, $5, $6)",
            id, sessionId, userId, hash, createdAt, createdAt + lifetime));

        try
        {
            await batch.ExecuteNonQueryAsync(cancellationToken);
        }
        // The user's account was deleted between its lookup and here: the foreign key refuses the installation
        catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ForeignKeyViolation)
        {
            return null;
        }

        return (sessionId, token);
    }

    /// <summary>
    ///     Swaps a refresh token for a new one, or returns null when it isn't the installation's current token, or has
    ///     expired. Either way the installation is then deleted, so a reused token signs its device out.
    /// </summary>
    public async Task<Rotated?> Rotate(string? refreshToken, CancellationToken cancellationToken)
    {
        if (!TryParse(refreshToken, out var id, out var presented))
            return null;

        var now = time.GetUtcNow();
        var (token, hash) = NewToken(id);

        await using (var rotate = dataSource.CreateCommand(
                         $"""
                          update {Table} set token_hash = $3, last_used_at = $4, expires_at = $5
                          where id = $1 and token_hash = $2 and expires_at > $4
                          returning user_id, session_id
                          """))
        {
            AddParameters(rotate.Parameters, id, presented, hash, now, now + lifetime);

            await using var reader = await rotate.ExecuteReaderAsync(cancellationToken);

            if (await reader.ReadAsync(cancellationToken))
                return new(reader.GetGuid(0), reader.GetGuid(1), token);
        }

        // Not the current token, or expired: either way this installation is done, and its open event streams end
        await using var delete = dataSource.CreateCommand(
            $"""
             with gone as (delete from {Table} where id = $1 returning user_id, session_id, expires_at <= $2 as expired)
             select gone.expired, {NotifySignedOut} from gone
             """);
        AddParameters(delete.Parameters, id, now);

        switch (await delete.ExecuteScalarAsync(cancellationToken))
        {
            case true:
                LogExpired(LogName(id));

                break;
            case false:
                LogReused(LogName(id));

                break;
        }

        return null;
    }

    /// <summary>
    ///     Deletes the installation the refresh token names, whether or not it is the current one, and ends its open
    ///     event streams.
    /// </summary>
    public async Task Revoke(string? refreshToken, CancellationToken cancellationToken)
    {
        if (!TryParse(refreshToken, out var id, out _))
            return;

        await using var delete = dataSource.CreateCommand(
            $"with gone as (delete from {Table} where id = $1 returning user_id, session_id) select {NotifySignedOut} from gone");
        AddParameters(delete.Parameters, id);
        await delete.ExecuteNonQueryAsync(cancellationToken);
    }

    /// <summary>
    ///     The session id of the development sign-in's installation for <paramref name="device" /> of the user
    ///     (<c>Authorization: Dev &lt;user&gt; &lt;device&gt;</c>, Development only), creating it on first use, or again
    ///     after it was signed out. Null when the user no longer exists.
    /// </summary>
    /// <remarks>
    ///     Both its ids are derived from the user and the device, so the same device is always the same installation,
    ///     and needs no schema of its own. It has no refresh token: its hash is random, and nobody holds the secret.
    ///     Its expiry and last use are renewed at most once a minute, so most requests write nothing.
    /// </remarks>
    public async Task<Guid?> EnsureDevInstallation(Guid userId, string device, CancellationToken cancellationToken)
    {
        var id = DevId("installation", userId, device);
        var sessionId = DevId("session", userId, device);
        var now = time.GetUtcNow();

        await using var command = dataSource.CreateCommand(
            $"""
             insert into {Table} (id, session_id, user_id, token_hash, created_at, last_used_at, expires_at)
             values ($1, $2, $3, $4, $5, $5, $6)
             on conflict (id) do update set last_used_at = excluded.last_used_at, expires_at = excluded.expires_at
             where {Table}.last_used_at < $7 or {Table}.expires_at <= $5
             """);

        AddParameters(command.Parameters, id, sessionId, userId, RandomNumberGenerator.GetBytes(SecretBytes), now,
            now + lifetime, now - TimeSpan.FromMinutes(1));

        try
        {
            await command.ExecuteNonQueryAsync(cancellationToken);
        }
        catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ForeignKeyViolation)
        {
            return null;
        }

        return sessionId;
    }

    /// <summary>A Guid derived from the user and the development device, one for each of an installation's two ids.</summary>
    private static Guid DevId(string purpose, Guid userId, string device) =>
        new(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes($"passel-dev-{purpose}:{userId:N}:{device}"))[..16]);

    /// <summary>Whether the installation with this session id still exists, for this user, and hasn't expired.</summary>
    public async Task<bool> IsActive(Guid sessionId, Guid userId, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"select exists (select from {Table} where session_id = $1 and user_id = $2 and expires_at > $3)");

        AddParameters(command.Parameters, sessionId, userId, time.GetUtcNow());

        return await command.ExecuteScalarAsync(cancellationToken) is true;
    }

    /// <summary>
    ///     The <c>pg_notify</c> that tells every API instance an installation was deleted, so that each ends that
    ///     installation's open event streams (<see cref="ItemNotification.SignedOut" />), for a <c>select</c> from a
    ///     <c>gone</c> that returned its <c>user_id</c> and <c>session_id</c>. In the deleting statement itself, so it
    ///     goes only when a row did, and only once that is committed.
    /// </summary>
    private static readonly string NotifySignedOut =
        $"pg_notify('{ItemNotification.Channel}', json_build_object('t', '{ItemNotification.SignedOut}', 'u', gone.user_id, " +
        $"'i', '{Guid.Empty}'::uuid, 's', gone.session_id)::text)";

    /// <summary>Reads a refresh token into its installation id and the SHA-256 of its secret.</summary>
    internal static bool TryParse(string? refreshToken, out Guid installationId, out byte[] secretHash)
    {
        installationId = Guid.Empty;
        secretHash = [];

        // 32 hex digits, a dot, and 43 base64url characters
        if (refreshToken is not { Length: 32 + 1 + 43 } || refreshToken[32] != '.')
            return false;

        if (!Guid.TryParseExact(refreshToken.AsSpan(0, 32), "N", out installationId))
            return false;

        Span<byte> secret = stackalloc byte[SecretBytes];

        if (Base64Url.DecodeFromChars(refreshToken.AsSpan(33), secret, out _, out var written) is not
                System.Buffers.OperationStatus.Done ||
            written != SecretBytes)
            return false;

        secretHash = SHA256.HashData(secret);

        return true;
    }

    private static (string Token, byte[] Hash) NewToken(Guid installationId)
    {
        Span<byte> secret = stackalloc byte[SecretBytes];
        RandomNumberGenerator.Fill(secret);

        return ($"{installationId:N}.{Base64Url.EncodeToString(secret)}", SHA256.HashData(secret));
    }

    internal static NpgsqlBatchCommand Command(string sql, params object[] values)
    {
        var command = new NpgsqlBatchCommand(sql);
        AddParameters(command.Parameters, values);

        return command;
    }

    internal static void AddParameters(NpgsqlParameterCollection parameters, params object[] values)
    {
        foreach (var value in values)
            parameters.Add(value is DateTimeOffset at
                ? new NpgsqlParameter { Value = at, NpgsqlDbType = NpgsqlDbType.TimestampTz }
                : new NpgsqlParameter { Value = value });
    }

    /// <summary>
    ///     How the logs name an installation: the start of its id's SHA-256. The id itself is half a refresh token, and
    ///     enough to sign the installation out, so it never reaches the logs.
    /// </summary>
    internal static string LogName(Guid installationId) =>
        Convert.ToHexStringLower(SHA256.HashData(installationId.ToByteArray()))[..12];

    [LoggerMessage(LogLevel.Information, "Signed installation {Installation} out: its refresh token had expired")]
    private partial void LogExpired(string installation);

    [LoggerMessage(LogLevel.Warning,
        "Signed installation {Installation} out: it presented a refresh token that was already rotated")]
    private partial void LogReused(string installation);
}
