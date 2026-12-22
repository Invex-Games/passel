# The database schema

The API keeps its data in PostgreSQL through Marten, in the `passel` schema. How that schema is created and changed depends on where the API runs:

| Where | Who changes the schema | The API connects as |
|-|-|-|
| Development (Aspire, the tests' shared fixture) | The API, at startup and as it runs (`AutoCreate.CreateOrUpdate`) | Whatever the connection string says |
| Everywhere else | The `db-migrate` step, before the API starts | `passel_api`, which has data access only |

Nothing changes for local work: `dotnet aspire run` works as before.

## The roles

[`src/Passel.Api/Database/roles.sql`](https://github.com/Invex-Games/passel/blob/main/src/Passel.Api/Database/roles.sql) creates two login roles. Run it as a superuser, connected to Passel's database, before the first `db-migrate`:

| Role | What it may do | Used by |
|-|-|-|
| `passel_owner` | Owns the database, so it can create the `passel` schema and everything in it. Not a superuser; it can't create roles or databases | `db-migrate` |
| `passel_api` | `SELECT`, `INSERT`, `UPDATE` and `DELETE` on the tables, `USAGE`, `SELECT` and `UPDATE` on the sequences, `EXECUTE` on the functions. It owns nothing, so it can't create, alter or drop anything in the schema, or create anything in `public` | The API |

The script may run any number of times. It sets no passwords: whatever runs it sets them afterwards with `ALTER ROLE ... PASSWORD`, from the deploy's secrets. `passel_api` gets its privileges from `db-migrate`, not from the script, because they are granted on the objects themselves: each run grants them on everything in the schema, and default privileges cover objects that `passel_owner` creates later. `Database:ApiRole` names a different role to grant them to; it must already exist, or `db-migrate` stops before changing anything.

If the `passel` schema already exists and belongs to another role, for example because a superuser ran the API against the database, change its owner, and its objects' owner, to `passel_owner` first.

## The migrate step

`db-migrate` is a command of the API, in the same image:

```
dotnet Passel.Api.dll db-migrate
```

Settings come from the environment (`Database__ApiRole`, for example). It reads the same configuration as the API (`ConnectionStrings:passel`, which here names `passel_owner`; the ids alphabet isn't needed), applies every change between this build's Marten configuration and the database, grants `passel_api` its privileges, and exits: 0 when it succeeded, anything else when it didn't. It never starts the web server or the API's background services. The deploy is to run it before it starts the API, and not start the API if it fails.

It applies changes with Marten's own migration (Weasel's `CreateOrUpdate`), with every table marked add-only:

- New tables, columns, indexes and functions are created.
- A column, index or foreign key that this build no longer declares is **left in place**, and the step logs a warning naming it.
- A change that Weasel can't make in place is refused, as `CreateOrUpdate` always refuses it, rather than made by dropping and recreating the table.

So running it twice changes nothing the second time, and running an older build's `db-migrate` against a newer schema leaves the newer tables, columns and indexes alone.

It logs every statement it runs, and names each object it left in place.

The API has JasperFx's other commands too, such as `db-dump <file>`, which writes the whole schema's DDL. Neither `db-patch` nor `db-apply` is add-only: `db-patch` writes a script that drops what this build doesn't declare, and `db-apply` runs one. Don't use them outside Development.

## The check at startup

Outside Development, before anything else starts, the API compares the database with its configuration. If a table, column, primary key, index, foreign key or function that this build declares is missing, `db-migrate` hasn't run for this build, so the API stops with an error that lists what is missing and says to run it. It never serves a request on a schema too old for it. The check needs the database: if PostgreSQL can't be reached, the API stops too, so the deploy is to start it once PostgreSQL is healthy.

Anything beyond that is accepted and logged at Information: extra columns, indexes or functions, and objects whose definition differs. A newer release's migration may have made them, and the previous release must still start on that schema after a rollback. Marten's own `db-assert` refuses any difference, so it would turn every rollback into an outage.

## Foreign keys to the user

Everything stored for a user has a foreign key from its `user_id` to the user's row, `passel.mt_doc_user(id)`, with `ON DELETE CASCADE`: the items (`mt_doc_item`), the installations with their refresh-token hashes (`installation`), the Android devices' push tokens (`push_token`), which also cascade from their installation, so signing a device out deletes its token, and the files' records (`file`), which also cascade from their item, so deleting the item deletes its file's record. So deleting the user's row, which is what deleting an account does, deletes the rest in the same statement, and a row written for a user that no longer exists is refused, so a send or a sign-in that raced the deletion leaves nothing behind ([the API contract](api/README.md#deleting)).

A new table of something per user declares the same foreign key, and then goes with the account with no other change. Something stored outside PostgreSQL, such as the files' bytes, can't, and is deleted after the account's transaction commits (`AccountDeletion` in the API).

**Files after a rollback.** A release from before files doesn't know them: its feed leaves file items out, and nothing can be uploaded or downloaded. Deleting an item or an account still deletes the files' records, through the foreign keys above, but not their bytes. The next release that knows files deletes those, since its sweep deletes bytes that have no record ([0019](decisions/0019-files.md)). A release that knows files but not their thumbnails deletes every thumbnail within about an hour and a quarter, since they are where it looks for uploads that broke off. The next release that knows them makes them again.

## Rollback

Production is deployed by image digest, with a one-command rollback to the previous tag ([0007](decisions/0007-no-pre-prod.md)). That is safe because migrations are add-only:

1. A deploy runs the new build's `db-migrate` as `passel_owner`, then starts the new build as `passel_api`. Its startup check passes, because the migration made everything it needs.
2. A rollback starts the previous build on the newer schema. Everything the previous build needs is still there, since nothing was dropped or renamed, so its startup check passes and it reads and writes as before. The new columns and indexes are ignored. Running the previous build's `db-migrate` first isn't needed; it leaves them in place.
3. Rolling forward again runs the new build's `db-migrate`, as any deploy does.

The tests start the previous build on a schema migrated by a newer one that adds a duplicated column and an index, and check that it starts, reads and writes.

One consequence to keep in mind when reviewing: rows written while the previous build ran don't fill in what the newer build added. A new duplicated column, for example, stays empty in rows the previous build writes after a rollback. Code that reads a new column must cope with that.

## Keeping migrations add-only

`SchemaBaselineTests` keeps the rule. [`tests/Passel.Api.Tests/schema-baseline.txt`](https://github.com/Invex-Games/passel/blob/main/tests/Passel.Api.Tests/schema-baseline.txt) lists every table, column with its type, index with its definition, function with its signature, sequence and foreign key that `db-migrate` makes on an empty database. The test migrates an empty database and compares:

- **A line removed or changed** fails the test. The change drops, renames or rewrites something the previous release may still use after a rollback. Renaming a document's alias or a duplicated field, changing a column's type, removing a field's index or changing which fields an index covers all show up here.
- **New lines** fail the test too, until the baseline records them, so that the next change is checked against them as well. Review them, then update the baseline:

  ```
  PASSEL_UPDATE_SCHEMA_BASELINE=1 dotnet test --project tests/Passel.Api.Tests -- --filter-class Passel.Api.Tests.SchemaBaselineTests
  ```

  and commit `schema-baseline.txt` with the change.

When reviewing a change to the schema:

- The baseline's diff should only add lines.
- Run `db-migrate` against a copy of production's database, or one migrated by the previous release, and read its log: it shows every statement it runs and what it left in place.
- Check that the previous release still works with what is added: a new column must allow nulls or have a default, and a new unique index must not reject what the previous release writes.

### Removing something

Removing a table, column or index for good takes two releases, and is done by hand:

1. A release stops using it, and the baseline drops its line. `db-migrate` leaves it in place and logs that it did.
2. Once no release that can be rolled back to uses it, drop it with SQL, as `passel_owner`, as a deliberate step of a later deploy.

## The tests

`SchemaTests` and `SchemaBaselineTests` each create a database of their own on the test server, run `roles.sql` in it, and run `db-migrate` as a separate process from the API's own build output, as the deploy will. They cover the migrate step, the API on the data-only role, the startup check against a database never migrated and against one older than the build, the data-only role being refused `CREATE`, `ALTER` and `DROP`, and a rollback. Roles belong to the whole server, so the connection in `PASSEL_TEST_POSTGRES`, when set, must be a superuser's.
