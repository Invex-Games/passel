using System.Runtime.CompilerServices;
using Passel.Api.Tests.Infrastructure;

namespace Passel.Api.Tests;

/// <summary>
///     The guard that keeps migrations add-only (docs/database.md). <c>schema-baseline.txt</c> lists every table,
///     column with its type, index with its definition, function, sequence and foreign key that <c>db-migrate</c> makes on an empty
///     database. A change that removes or alters a line would drop, rename or rewrite something that the previous
///     release may still use after a rollback, so this test fails on it. A change that only adds lines fails too,
///     until the baseline records them, so that the next change is checked against them as well.
/// </summary>
public sealed class SchemaBaselineTests(ApiFixture fixture)
{
    /// <summary>Set to <c>1</c> to rewrite the baseline from this build's schema, after reviewing the change.</summary>
    public const string UpdateVariable = "PASSEL_UPDATE_SCHEMA_BASELINE";

    private const string Catalog =
        """
        select 'table ' || tablename
        from pg_tables where schemaname = 'passel'
        union all
        select format('column %s.%s %s%s', c.relname, a.attname, format_type(a.atttypid, a.atttypmod),
                      case when a.attnotnull then ' not null' else '' end)
        from pg_attribute a join pg_class c on c.oid = a.attrelid
        where c.relnamespace = 'passel'::regnamespace and c.relkind in ('r', 'p') and a.attnum > 0 and not a.attisdropped
        union all
        select format('index %s.%s: %s', tablename, indexname, indexdef)
        from pg_indexes where schemaname = 'passel'
        union all
        select format('function %s(%s) returns %s', proname, pg_get_function_identity_arguments(oid),
                      pg_get_function_result(oid))
        from pg_proc where pronamespace = 'passel'::regnamespace
        union all
        select 'sequence ' || sequencename
        from pg_sequences where schemaname = 'passel'
        union all
        select format('foreign key %s.%s: %s', c.relname, k.conname, pg_get_constraintdef(k.oid))
        from pg_constraint k join pg_class c on c.oid = k.conrelid
        where k.connamespace = 'passel'::regnamespace and k.contype = 'f'
        order by 1
        """;

    [Fact]
    public async Task The_schema_only_adds_to_the_baseline()
    {
        await using var database = await SchemaDatabase.Create(fixture);

        var (exitCode, output) = await SchemaDatabase.RunMigrate(database.Owner);
        Assert.True(exitCode == 0, output);

        var actual = await database.Query(database.Admin, Catalog);

        if (Environment.GetEnvironmentVariable(UpdateVariable) == "1")
        {
            await File.WriteAllTextAsync(SourcePath(), string.Join("\n", actual) + "\n",
                TestContext.Current.CancellationToken);

            return;
        }

        // The copy next to the tests, since a build may map the source paths away
        var baseline = (await File.ReadAllLinesAsync(Path.Combine(AppContext.BaseDirectory, "schema-baseline.txt"),
                TestContext.Current.CancellationToken))
            .Where(line => line.Length > 0)
            .ToList();

        var removed = baseline.Except(actual).ToList();
        var added = actual.Except(baseline).ToList();

        Assert.True(removed.Count == 0,
            "This change drops, renames or alters what the previous release may use after a rollback, and migrations " +
            "are add-only (docs/database.md). Removed or changed:\n" + string.Join('\n', removed));

        Assert.True(added.Count == 0,
            $"The schema has new objects. Review them, then run the tests with {UpdateVariable}=1 to add them to " +
            "schema-baseline.txt. New:\n" + string.Join('\n', added));
    }

    /// <summary>The baseline in the checkout, which the update rewrites.</summary>
    private static string SourcePath([CallerFilePath] string source = "") =>
        Path.Combine(Path.GetDirectoryName(source)!, "schema-baseline.txt");
}
