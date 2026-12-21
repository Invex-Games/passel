using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Events;

namespace Passel.Api.Devices;

/// <summary>The kinds of client a device can be: the same three that report errors.</summary>
public static class DeviceKinds
{
    public const string Android = "android";
    public const string Web = "web";
    public const string Extension = "extension";

    public static readonly string[] All = [Android, Web, Extension];
}

/// <summary>One of a user's devices, as the database has it.</summary>
public sealed record DeviceRow(
    Guid SessionId,
    string? Name,
    string? Kind,
    DateTimeOffset SignedInAt,
    DateTimeOffset LastSeenAt,
    bool Push);

/// <summary>
///     A user's devices (decision 0018). A device is an installation: each sign-in is one, with its own refresh token.
///     This reads and changes the installation table that <see cref="Installations" /> keeps the tokens in, by
///     session id only: the installation id is half a refresh token, and never leaves the API.
/// </summary>
public sealed partial class DeviceStore(NpgsqlDataSource dataSource, TimeProvider time, ILogger<DeviceStore> logger)
{
    private const string Table = Installations.Table;

    /// <summary>The user's devices that are still signed in, most recently seen first.</summary>
    public async Task<List<DeviceRow>> List(Guid userId, CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"""
             select i.session_id, i.name, i.kind, i.created_at, i.last_used_at, p.installation_id is not null
             from {Table} i left join {PushTokens.Table} p on p.installation_id = i.id
             where i.user_id = $1 and i.expires_at > $2
             order by i.last_used_at desc, i.created_at desc
             """);

        Installations.AddParameters(command.Parameters, userId, time.GetUtcNow());

        var devices = new List<DeviceRow>();

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);

        while (await reader.ReadAsync(cancellationToken))
            devices.Add(new(reader.GetGuid(0),
                reader.IsDBNull(1) ? null : reader.GetString(1),
                reader.IsDBNull(2) ? null : reader.GetString(2),
                reader.GetFieldValue<DateTimeOffset>(3),
                reader.GetFieldValue<DateTimeOffset>(4),
                reader.GetBoolean(5)));

        return devices;
    }

    /// <summary>
    ///     Sets the name and kind of the caller's own device. False when the installation is gone: it was signed out
    ///     after this request was authenticated.
    /// </summary>
    public async Task<bool> Describe(Guid sessionId, Guid userId, string name, string kind,
        CancellationToken cancellationToken)
    {
        await using var command = dataSource.CreateCommand(
            $"update {Table} set name = $3, kind = $4 where session_id = $1 and user_id = $2 and expires_at > $5");

        Installations.AddParameters(command.Parameters, sessionId, userId, name, kind, time.GetUtcNow());

        return await command.ExecuteNonQueryAsync(cancellationToken) > 0;
    }

    /// <summary>
    ///     Signs out the user's device with this session id: deletes its installation, which revokes its refresh token
    ///     and its access tokens from the next request on, and takes its push token with it through the foreign key.
    ///     The same statement notifies every API instance, which ends the device's open event streams. False when the
    ///     user has no such device.
    /// </summary>
    public async Task<bool> SignOut(Guid userId, Guid sessionId, CancellationToken cancellationToken)
    {
        var notification = new ItemNotification(ItemNotification.SignedOut, userId, Guid.Empty, sessionId).ToJson();

        // One statement, so the notification goes only when a row did, and only once it is committed
        await using var command = dataSource.CreateCommand(
            $"""
             with gone as (delete from {Table} where user_id = $1 and session_id = $2 returning id)
             select gone.id, pg_notify($3, $4) from gone
             """);

        Installations.AddParameters(command.Parameters, userId, sessionId, ItemNotification.Channel, notification);

        if (await command.ExecuteScalarAsync(cancellationToken) is not Guid installationId)
            return false;

        LogSignedOut(Installations.LogName(installationId));

        return true;
    }

    [LoggerMessage(LogLevel.Information, "Signed installation {Installation} out from another device")]
    private partial void LogSignedOut(string installation);
}
