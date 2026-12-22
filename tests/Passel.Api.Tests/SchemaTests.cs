using JasperFx;
using Marten;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Options;
using Npgsql;
using Passel.Api.Database;
using Passel.Api.Events;
using Passel.Api.Items;
using Passel.Api.Tests.Infrastructure;
using Passel.Api.Users;
using Weasel.Core;

namespace Passel.Api.Tests;

/// <summary>
///     The schema outside Development (docs/database.md): the <c>db-migrate</c> step as the schema's owner, the API
///     on the data-only role, its check at startup, and the add-only rule that keeps a rollback safe. Each test has a
///     database of its own.
/// </summary>
public sealed class SchemaTests(ApiFixture fixture)
{
    private static CancellationToken Token => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Migrate_applies_the_schema_as_the_owner_and_grants_the_api_role_data_access()
    {
        await using var database = await SchemaDatabase.Create(fixture);

        var (exitCode, output) = await SchemaDatabase.RunMigrate(database.Owner);

        Assert.True(exitCode == 0, output);

        var tables = await database.Query(database.Admin,
            "select tablename || ' ' || tableowner from pg_tables where schemaname = 'passel' order by 1");

        Assert.Contains("mt_doc_item passel_owner", tables);
        Assert.Contains("mt_doc_user passel_owner", tables);

        var privileges = await database.Query(database.Admin,
            """
            select format('tables %s, functions %s',
                (select bool_and(has_table_privilege('passel_api', format('passel.%I', tablename), privilege))
                 from pg_tables
                 cross join unnest(array['select', 'insert', 'update', 'delete']) as privilege
                 where schemaname = 'passel'),
                (select bool_and(has_function_privilege('passel_api', oid, 'execute'))
                 from pg_proc where pronamespace = 'passel'::regnamespace))
            """);

        Assert.Equal(["tables t, functions t"], privileges);
    }

    [Fact]
    public async Task Migrate_run_again_changes_nothing()
    {
        await using var database = await SchemaDatabase.Create(fixture);

        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        var (exitCode, output) = await SchemaDatabase.RunMigrate(database.Owner);
        Assert.True(exitCode == 0, output);

        await using var store = Store(database.Api);
        var migration = await store.Storage.Database.CreateMigrationAsync(Token);

        Assert.Equal(SchemaPatchDifference.None, migration.Difference);
    }

    [Fact]
    public async Task Migrate_fails_when_the_api_role_does_not_exist()
    {
        await using var database = await SchemaDatabase.Create(fixture);

        var (exitCode, output) = await SchemaDatabase.RunMigrate(database.Owner, ("Database__ApiRole", "passel_nobody"));

        Assert.NotEqual(0, exitCode);

        Assert.Contains("The role passel_nobody (Database:ApiRole) does not exist", Words(output));
        Assert.Empty(await database.Query(database.Admin, "select tablename from pg_tables where schemaname = 'passel'"));
    }

    [Fact]
    public async Task The_api_runs_on_the_data_only_role_once_migrated()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        await using var api = new ApiFactory(database.Api, "Production");
        api.StartServer();

        await AssertReadsAndWrites(api.Services.GetRequiredService<IDocumentStore>());
    }

    [Fact]
    public async Task The_api_refuses_to_start_on_a_database_that_was_never_migrated()
    {
        await using var database = await SchemaDatabase.Create(fixture);

        await using var api = new ApiFactory(database.Api, "Production");
        var error = AssertStartFails(api);

        Assert.Contains("schema passel", error);
        Assert.Contains("passel.mt_doc_item", error);
        Assert.Contains("passel.mt_doc_user", error);
    }

    [Fact]
    public async Task The_api_refuses_to_start_on_a_schema_older_than_its_build()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        // As if this build had added the duplicated user_id column and its index, and db-migrate hadn't run for it
        await database.Execute(database.Owner, "alter table passel.mt_doc_item drop column user_id");

        await using var api = new ApiFactory(database.Api, "Production");
        var error = AssertStartFails(api);

        Assert.Contains("column user_id of passel.mt_doc_item", error);
        Assert.Contains("index mt_doc_item_idx_user_idid of passel.mt_doc_item", error);
    }

    [Fact]
    public async Task The_api_refuses_to_start_without_a_primary_key()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        // With the foreign key of the files, which refers to it
        await database.Execute(database.Owner, "alter table passel.mt_doc_item drop constraint pkey_mt_doc_item_id cascade");

        await using var api = new ApiFactory(database.Api, "Production");
        var error = AssertStartFails(api);

        Assert.Contains("primary key pkey_mt_doc_item_id of passel.mt_doc_item", error);
    }

    [Theory]
    [InlineData("create table passel.extra (id int)")]
    [InlineData("alter table passel.mt_doc_item add column extra text")]
    [InlineData("drop table passel.mt_doc_item")]
    [InlineData("create index extra on passel.mt_doc_item (data)")]
    [InlineData("create or replace function passel.extra() returns int language sql as 'select 1'")]
    [InlineData("drop function passel.mt_jsonb_patch")]
    [InlineData("create table public.extra (id int)")]
    [InlineData("create schema extra")]
    public async Task The_data_only_role_cannot_change_the_schema(string sql)
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        var error = await Assert.ThrowsAsync<PostgresException>(() => database.Execute(database.Api, sql));

        // insufficient_privilege, which covers "must be owner of"
        Assert.Equal(PostgresErrorCodes.InsufficientPrivilege, error.SqlState);
    }

    [Fact]
    public async Task After_a_rollback_the_previous_release_runs_on_the_newer_schema()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        await MigrateNewerRelease(database);

        // This build is the previous release: it starts, and reads and writes, on what the newer one migrated
        await using var api = new ApiFactory(database.Api, "Production");
        api.StartServer();

        await AssertReadsAndWrites(api.Services.GetRequiredService<IDocumentStore>());
    }

    [Fact]
    public async Task Migrate_leaves_what_a_newer_release_added()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await MigrateNewerRelease(database);

        // This build's db-migrate, as a rollback that runs it would
        var (exitCode, output) = await SchemaDatabase.RunMigrate(database.Owner);
        Assert.True(exitCode == 0, output);

        // It withheld the drops it would otherwise have made, and said so
        var said = Words(output);
        Assert.Contains("Left the column kind of passel.mt_doc_item in place", said);
        Assert.Contains("Left the index mt_doc_item_idx_kind of passel.mt_doc_item in place", said);

        var columns = await database.Query(database.Admin,
            "select column_name from information_schema.columns where table_schema = 'passel' and table_name = 'mt_doc_item'");

        Assert.Contains("kind", columns);

        var indexes = await database.Query(database.Admin,
            "select indexname from pg_indexes where schemaname = 'passel' and tablename = 'mt_doc_item'");

        Assert.Contains("mt_doc_item_idx_kind", indexes);
    }

    /// <summary>The output with every run of whitespace made one space, since JasperFx wraps at the console's width.</summary>
    private static string Words(string output) =>
        string.Join(' ', output.Split((char[])['\r', '\n', '\t', ' '], StringSplitOptions.RemoveEmptyEntries));

    /// <summary>A store with this build's configuration outside Development, on <paramref name="connectionString" />.</summary>
    private static DocumentStore Store(string connectionString, Action<StoreOptions>? newer = null) =>
        DocumentStore.For(options =>
        {
            options.Connection(connectionString);
            PasselStore.Configure(options, isDevelopment: false);
            newer?.Invoke(options);
        });

    /// <summary>
    ///     Migrates as a newer release would that adds to the schema: a duplicated column with an index, which also
    ///     changes the item's upsert function.
    /// </summary>
    private static async Task MigrateNewerRelease(SchemaDatabase database)
    {
        await using var store = Store(database.Owner, options =>
            options.Schema.For<ItemDocument>().Duplicate(i => i.Kind));

        await using var dataSource = NpgsqlDataSource.Create(database.Owner);

        await new DatabaseMigrator(store, dataSource, Options.Create(new DatabaseOptions()),
            NullLogger<DatabaseMigrator>.Instance).MigrateAsync(Token);
    }

    /// <summary>What the API does with the database: users, items, their notifications, and deletes.</summary>
    private static async Task AssertReadsAndWrites(IDocumentStore store)
    {
        var user = new UserDocument { Id = Guid.CreateVersion7(), DevName = $"schema-{Guid.NewGuid():N}" };

        var item = new ItemDocument
        {
            Id = Guid.CreateVersion7(),
            UserId = user.Id,
            Kind = ItemKinds.Note,
            CreatedAt = DateTimeOffset.UtcNow,
            Text = "hello",
        };

        await using (var session = store.LightweightSession())
        {
            session.Store(user);
            session.Store(item);
            session.QueueNotification(new(ItemNotification.Created, user.Id, item.Id));
            await session.SaveChangesAsync(Token);
        }

        await using (var session = store.QuerySession())
        {
            var feed = await session.Query<ItemDocument>().Where(i => i.UserId == user.Id).ToListAsync(Token);
            Assert.Equal("hello", Assert.Single(feed).Text);
        }

        await using (var session = store.LightweightSession())
        {
            session.Delete<ItemDocument>(item.Id);
            await session.SaveChangesAsync(Token);
        }

        await using (var session = store.QuerySession())
            Assert.Null(await session.LoadAsync<ItemDocument>(item.Id, Token));
    }

    /// <summary>Asserts that the API fails to start, and returns what it said.</summary>
    private static string AssertStartFails(ApiFactory api)
    {
        var error = Assert.ThrowsAny<Exception>(api.StartServer);

        var messages = string.Join(" | ", Chain(error).Select(e => e.Message));
        Assert.Contains("older than this build of the API", messages);

        return messages;

        static IEnumerable<Exception> Chain(Exception? e)
        {
            for (; e is not null; e = e.InnerException)
                yield return e;
        }
    }
}
