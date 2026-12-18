using System.Text.RegularExpressions;
using JasperFx;
using Marten;
using Microsoft.Extensions.Options;
using Npgsql;
using Weasel.Core;

namespace Passel.Api.Database;

/// <summary>Settings for the database roles (docs/database.md).</summary>
public sealed class DatabaseOptions
{
    public const string SectionName = "Database";

    /// <summary>The role the API connects as outside Development, which <c>db-migrate</c> grants data access to.</summary>
    public string ApiRole { get; set; } = "passel_api";
}

/// <summary>
///     Brings the database up to the schema this build declares, and grants the API's role data access to it. The
///     <c>db-migrate</c> command runs it, connected as the schema's owner; outside Development the API itself never
///     changes the schema.
/// </summary>
/// <remarks>
///     Migrations are add-only, so that the previous release still runs after a rollback (decision 0007): every table
///     is marked <see cref="ITable.AddOnlyMigrations" />, so a column, index or foreign key that this build no longer
///     declares is left in place and logged instead of dropped. A change that could only be made by dropping and
///     recreating a table fails the migration, as it does under <see cref="AutoCreate.CreateOrUpdate" />.
/// </remarks>
public sealed partial class DatabaseMigrator(
    IDocumentStore store,
    NpgsqlDataSource dataSource,
    IOptions<DatabaseOptions> options,
    ILogger<DatabaseMigrator> logger)
{
    public async Task MigrateAsync(CancellationToken cancellationToken)
    {
        var apiRole = options.Value.ApiRole;
        var quotedRole = QuoteIdentifier(apiRole);

        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);

        // Checked first, so a migration never runs that the API then can't use
        if (!await RoleExistsAsync(connection, apiRole, cancellationToken))
            throw new InvalidOperationException(
                $"The role {apiRole} (Database:ApiRole) does not exist: create the roles first (docs/database.md).");

        MakeAddOnly(store);

        var migration = await store.Storage.Database.CreateMigrationAsync(cancellationToken);

        foreach (var delta in migration.Deltas.OfType<ISchemaObjectDeltaWithWithheldDrops>())
        foreach (var withheld in delta.WithheldDrops)
            LogDropWithheld(withheld, ((ISchemaObjectDelta)delta).SchemaObject.Identifier.QualifiedName);

        // The store's own threshold is None outside Development, so this call raises it. Weasel builds each schema
        // object once per store, so the add-only flags set above are the ones this migration reads
        await store.Storage.ApplyAllConfiguredChangesToDatabaseAsync(AutoCreate.CreateOrUpdate);
        LogApplied(migration.Difference, PasselStore.SchemaName);

        await using (var grant = new NpgsqlCommand(GrantSql(PasselStore.SchemaName, quotedRole), connection))
            await grant.ExecuteNonQueryAsync(cancellationToken);

        LogGranted(apiRole);
    }

    /// <summary>
    ///     Marks every table add-only. Called before the store's schema objects are first used, since Weasel builds
    ///     them once.
    /// </summary>
    internal static void MakeAddOnly(IDocumentStore store)
    {
        foreach (var table in store.Storage.AllObjects().OfType<ITable>())
            table.AddOnlyMigrations = true;
    }

    /// <summary>
    ///     Data access on everything in the schema, now and, through default privileges, on what this role creates
    ///     there later. Every statement may run any number of times.
    /// </summary>
    internal static string GrantSql(string schema, string quotedRole) =>
        $"""
         grant usage on schema {schema} to {quotedRole};
         grant select, insert, update, delete on all tables in schema {schema} to {quotedRole};
         grant usage, select, update on all sequences in schema {schema} to {quotedRole};
         grant execute on all functions in schema {schema} to {quotedRole};
         alter default privileges in schema {schema} grant select, insert, update, delete on tables to {quotedRole};
         alter default privileges in schema {schema} grant usage, select, update on sequences to {quotedRole};
         alter default privileges in schema {schema} grant execute on functions to {quotedRole};
         """;

    private static async Task<bool> RoleExistsAsync(NpgsqlConnection connection, string role,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("select exists (select from pg_roles where rolname = $1)",
            connection);

        command.Parameters.Add(new() { Value = role });

        return await command.ExecuteScalarAsync(cancellationToken) is true;
    }

    /// <summary>Quotes a role name, accepting only a plain identifier, so a misconfigured value never reaches SQL.</summary>
    internal static string QuoteIdentifier(string name) =>
        IdentifierPattern().IsMatch(name)
            ? $"\"{name}\""
            : throw new InvalidOperationException($"Database:ApiRole '{name}' is not a plain role name.");

    [GeneratedRegex("^[a-z_][a-z0-9_]{0,62}$")]
    private static partial Regex IdentifierPattern();

    [LoggerMessage(LogLevel.Warning,
        "Left the {Withheld} of {Table} in place: this build no longer declares it, and migrations are add-only. Drop it by hand once no release that can be rolled back to uses it")]
    private partial void LogDropWithheld(string withheld, string table);

    [LoggerMessage(LogLevel.Information, "Applied the schema to {Schema} (it was {Difference})")]
    private partial void LogApplied(SchemaPatchDifference difference, string schema);

    [LoggerMessage(LogLevel.Information, "Granted {Role} data access to the schema")]
    private partial void LogGranted(string role);
}
