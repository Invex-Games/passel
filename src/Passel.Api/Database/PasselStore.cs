using JasperFx;
using Marten;
using Marten.Schema;
using Passel.Api.Auth;
using Passel.Api.Items;
using Passel.Api.Users;

namespace Passel.Api.Database;

/// <summary>The Marten configuration: the schema, the documents and who may change the schema.</summary>
public static class PasselStore
{
    /// <summary>The PostgreSQL schema that holds every Marten object.</summary>
    public const string SchemaName = "passel";

    /// <summary>
    ///     What a foreign key to the user does when the user is deleted. Marten 10's and Weasel's foreign keys still
    ///     take Weasel's older enum, which is marked obsolete in favour of <c>Weasel.Core.CascadeAction</c>, so it is
    ///     named once here.
    /// </summary>
#pragma warning disable CS0618
    internal const Weasel.Postgresql.CascadeAction CascadeOnDelete = Weasel.Postgresql.CascadeAction.Cascade;
#pragma warning restore CS0618

    /// <summary>
    ///     Declares Passel's documents. In Development the API creates and updates the schema as it runs; everywhere
    ///     else it changes nothing, and the <c>db-migrate</c> step applies the schema first (docs/database.md).
    /// </summary>
    public static void Configure(StoreOptions options, bool isDevelopment)
    {
        options.DatabaseSchemaName = SchemaName;

        options.Schema.For<UserDocument>()
            .DocumentAlias("user")
            .UniqueIndex(UniqueIndexType.DuplicatedField, u => u.DevName!)
            // Users from a sign-in are keyed by issuer and subject. Both are null for a development user, and
            // PostgreSQL never counts nulls as equal, so development users don't collide
            .UniqueIndex(UniqueIndexType.DuplicatedField, "mt_doc_user_idx_issuer_subject", u => u.Issuer!, u => u.Subject!);

        // The feed reads a user's items newest first: the index on the columns (user_id, id) serves it. Setting the
        // duplicated field's index columns is ignored, so the composite index is declared on its own.
        // Every item belongs to a user, and goes with it: deleting the user deletes its items in the same statement,
        // and an item sent for a user that is already gone is refused (docs/database.md)
        options.Schema.For<ItemDocument>()
            .DocumentAlias("item")
            .Duplicate(i => i.UserId)
            .Index([i => i.UserId, i => i.Id])
            .ForeignKey<UserDocument>(i => i.UserId, fk => fk.OnDelete = CascadeOnDelete);

        // Installations and their refresh tokens: a plain table, so that a refresh is one conditional update
        options.Storage.ExtendedSchemaObjects.Add(Installations.Definition());

        // The Android devices' FCM tokens, one per installation, after the installations they refer to
        options.Storage.ExtendedSchemaObjects.Add(Devices.PushTokens.Definition());

        // The files' records, after the items they refer to; their bytes are on disk (decision 0019)
        options.Storage.ExtendedSchemaObjects.Add(Files.StoredFiles.Definition());

        options.AutoCreateSchemaObjects = isDevelopment ? AutoCreate.CreateOrUpdate : AutoCreate.None;
    }
}
