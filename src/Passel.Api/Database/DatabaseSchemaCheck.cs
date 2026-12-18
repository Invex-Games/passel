using Marten;
using Weasel.Core;
using Weasel.Postgresql.Tables;

namespace Passel.Api.Database;

/// <summary>
///     Outside Development, checks before anything else starts that the database has everything this build declares:
///     its tables, their columns and indexes, and its functions. When something is missing, <c>db-migrate</c> hasn't
///     run for this build, and the API stops with a message that says what is missing, before it serves a request.
/// </summary>
/// <remarks>
///     Anything more than that is accepted and logged, not refused: after a rollback the previous release runs on a
///     schema that a newer one added to, which add-only migrations keep compatible (docs/database.md). Marten's own
///     <c>AssertDatabaseMatchesConfigurationAsync</c> refuses any difference, so it would turn every rollback into an
///     outage.
/// </remarks>
public sealed partial class DatabaseSchemaCheck(IDocumentStore store, ILogger<DatabaseSchemaCheck> logger)
    : IHostedLifecycleService
{
    /// <summary>Runs before every hosted service's <c>StartAsync</c>, so before the listener and before Kestrel.</summary>
    public async Task StartingAsync(CancellationToken cancellationToken)
    {
        var migration = await store.Storage.Database.CreateMigrationAsync(cancellationToken);

        if (Missing(migration) is { Count: > 0 } missing)
            throw new InvalidOperationException(
                "The database's schema is older than this build of the API, so it won't start. Run db-migrate for " +
                $"this build first (docs/database.md). Missing: {string.Join("; ", missing)}.");

        foreach (var delta in migration.Deltas.Where(d => d.Difference != SchemaPatchDifference.None))
            LogDifferenceAccepted(delta.SchemaObject.Identifier.QualifiedName, delta.Difference);
    }

    /// <summary>What this build declares and the database lacks.</summary>
    internal static List<string> Missing(SchemaMigration migration)
    {
        List<string> missing = [];

        foreach (var delta in migration.Deltas)
        {
            var name = delta.SchemaObject.Identifier.QualifiedName;

            if (delta.Difference == SchemaPatchDifference.Create)
            {
                // Weasel's name for the delta that creates the schema itself
                missing.Add(name == "Database.Schemas" ? $"schema {PasselStore.SchemaName}" : name);

                continue;
            }

            if (delta is not TableDelta { Expected: var expected, Actual: { } actual })
                continue;

            // Weasel keeps the primary key apart from the indexes
            if (expected.PrimaryKeyColumns.Count > 0 && actual.PrimaryKeyColumns.Count == 0)
                missing.Add($"primary key {expected.PrimaryKeyName} of {name}");

            missing.AddRange(expected.Columns
                .Where(c => !actual.HasColumn(c.Name))
                .Select(c => $"column {c.Name} of {name}"));

            missing.AddRange(expected.Indexes
                .Where(i => !actual.HasIndex(i.Name))
                .Select(i => $"index {i.Name} of {name}"));

            missing.AddRange(expected.ForeignKeys
                .Where(k => !actual.ForeignKeys.Any(a => string.Equals(a.Name, k.Name, StringComparison.OrdinalIgnoreCase)))
                .Select(k => $"foreign key {k.Name} of {name}"));
        }

        return missing;
    }

    public Task StartAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StartedAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StoppingAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StopAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StoppedAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    [LoggerMessage(LogLevel.Information,
        "{SchemaObject} differs from this build ({Difference}) but has everything it needs: a newer release's migration may have added to it")]
    private partial void LogDifferenceAccepted(string schemaObject, SchemaPatchDifference difference);
}
