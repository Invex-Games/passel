using Marten;
using MartenSessionOptions = Marten.Services.SessionOptions;
using Npgsql;
using Passel.Api.Ids;

namespace Passel.Api.Users;

/// <summary>
///     Finds users, creates a development user on its first request, and a Google user on its first sign-in, within
///     the signup cap (decision 0006).
/// </summary>
public sealed class UserAccounts(
    IDocumentStore store,
    NpgsqlDataSource dataSource,
    IdGenerator idGenerator,
    SignupOptions signup,
    ILogger<UserAccounts> logger)
{
    /// <summary>
    ///     The key of the transaction-level advisory lock that account creation takes, so that creations queue and
    ///     there is never one account past the cap. Fixed: every API process must use the same one.
    /// </summary>
    public const long SignupLockKey = 0x7061_7373_656C_0006; // "passel", then the decision's number


    // Serialises creation in this process, so the clients that all start as `dev` don't race each other into the
    // unique index on every first run. The index still settles a race between processes.
    private readonly SemaphoreSlim _creating = new(1, 1);

    public async Task<UserDocument?> Find(Guid id, CancellationToken cancellationToken)
    {
        await using var session = store.QuerySession();

        return await session.LoadAsync<UserDocument>(id, cancellationToken);
    }

    /// <summary>The user with this development name, created if there is none yet.</summary>
    public async Task<UserDocument> FindOrCreateDevUser(string name, CancellationToken cancellationToken)
    {
        if (await FindDevUser(name, cancellationToken) is { } existing)
            return existing;

        await _creating.WaitAsync(cancellationToken);

        try
        {
            if (await FindDevUser(name, cancellationToken) is { } created)
                return created;

            var (id, createdAt) = idGenerator.Next();

            var user = new UserDocument
            {
                Id = id,
                DevName = name,
                Name = name,
                CreatedAt = createdAt,
            };

            await using var session = store.LightweightSession();
            session.Insert(user);

            try
            {
                await session.SaveChangesAsync(cancellationToken);
            }
            catch (Exception ex) when (IsUniqueViolation(ex))
            {
                logger.LogDebug("Another process created development user {Name} first", name);

                return await FindDevUser(name, cancellationToken) ??
                       throw new InvalidOperationException($"Development user {name} vanished after a conflict", ex);
            }

            logger.LogInformation("Created development user {Name}", name);

            return user;
        }
        finally
        {
            _creating.Release();
        }
    }

    /// <summary>
    ///     The user this sign-in is keyed to, created on its first sign-in. Keeps the name to show up to date with
    ///     the issuer's. Null when there is no such user yet and Passel is full: the cap is reached, and the identity
    ///     isn't on the allow list. An existing user always signs in.
    /// </summary>
    public async Task<UserDocument?> FindOrCreateSignedInUser(Auth.GoogleIdentity identity,
        CancellationToken cancellationToken)
    {
        if (await FindSignedInUser(identity, cancellationToken) is { } existing)
            return await KeepNameCurrent(existing, identity.Name, cancellationToken);

        await _creating.WaitAsync(cancellationToken);

        try
        {
            if (await FindSignedInUser(identity, cancellationToken) is { } created)
                return await KeepNameCurrent(created, identity.Name, cancellationToken);

            return await CreateSignedInUser(identity, cancellationToken);
        }
        finally
        {
            _creating.Release();
        }
    }

    /// <summary>
    ///     Creates the account, or returns null when Passel is full. Only a new account comes here: an existing one
    ///     always signs in (decision 0006).
    /// </summary>
    /// <remarks>
    ///     One transaction takes the advisory lock, looks for the user again (another process may have created it
    ///     while this one waited), counts the accounts from a sign-in, and inserts only below the cap or for an
    ///     allow-listed identity. Concurrent creations, in any process, queue on the lock, so the count each sees is
    ///     final until it commits. Development users aren't counted: they exist only in Development, and are created
    ///     outside the lock.
    /// </remarks>
    private async Task<UserDocument?> CreateSignedInUser(Auth.GoogleIdentity identity, CancellationToken cancellationToken)
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(cancellationToken);

        await using (var lockCommand = new NpgsqlCommand("select pg_advisory_xact_lock($1)", connection, transaction))
        {
            lockCommand.Parameters.Add(new() { Value = SignupLockKey });
            await lockCommand.ExecuteNonQueryAsync(cancellationToken);
        }

        await using var session = store.LightweightSession(MartenSessionOptions.ForTransaction(transaction, shouldAutoCommit: false));

        if (await session.Query<UserDocument>()
                .FirstOrDefaultAsync(u => u.Issuer == identity.Issuer && u.Subject == identity.Subject,
                    cancellationToken) is { } existing)
            return await KeepNameCurrent(existing, identity.Name, cancellationToken);

        var accounts = await session.Query<UserDocument>().CountAsync(u => u.Issuer != null, cancellationToken);

        if (accounts >= signup.Cap && !signup.Allows(identity))
        {
            // Nothing about who: the log says only that someone was turned away
            logger.LogInformation("Refused a new sign-in: Passel is full ({Accounts} of {Cap} accounts)", accounts,
                signup.Cap);

            return null;
        }

        var (id, createdAt) = idGenerator.Next();

        var user = new UserDocument
        {
            Id = id,
            Issuer = identity.Issuer,
            Subject = identity.Subject,
            Name = identity.Name,
            CreatedAt = createdAt,
        };

        session.Insert(user);

        try
        {
            await session.SaveChangesAsync(cancellationToken);
            await transaction.CommitAsync(cancellationToken);
        }
        catch (Exception ex) when (IsUniqueViolation(ex))
        {
            logger.LogDebug("Another process created the user for this sign-in first");

            return await FindSignedInUser(identity, cancellationToken) ??
                   throw new InvalidOperationException("The user for a sign-in vanished after a conflict", ex);
        }

        // Never the subject, the name or the email: the log is kept 14 days and says nothing about who signed up
        logger.LogInformation(accounts >= signup.Cap
            ? "Created a user for a new sign-in past the cap, from the allow list"
            : "Created a user for a new sign-in");

        return user;
    }

    private async Task<UserDocument> KeepNameCurrent(UserDocument user, string? name, CancellationToken cancellationToken)
    {
        if (name is null || name == user.Name)
            return user;

        user.Name = name;

        await using var session = store.LightweightSession();
        session.Update(user);

        try
        {
            await session.SaveChangesAsync(cancellationToken);
        }
        // The account was deleted since it was found. An update never recreates it; the sign-in goes on, and the
        // installation's foreign key refuses it
        catch (Marten.Exceptions.NonExistentDocumentException)
        {
            logger.LogDebug("A signed-in user's account was deleted while it signed in");
        }

        return user;
    }

    private async Task<UserDocument?> FindSignedInUser(Auth.GoogleIdentity identity, CancellationToken cancellationToken)
    {
        await using var session = store.QuerySession();

        return await session.Query<UserDocument>()
            .FirstOrDefaultAsync(u => u.Issuer == identity.Issuer && u.Subject == identity.Subject, cancellationToken);
    }

    private async Task<UserDocument?> FindDevUser(string name, CancellationToken cancellationToken)
    {
        await using var session = store.QuerySession();

        return await session.Query<UserDocument>().FirstOrDefaultAsync(u => u.DevName == name, cancellationToken);
    }

    private static bool IsUniqueViolation(Exception? ex)
    {
        for (; ex is not null; ex = ex.InnerException)
            if (ex is PostgresException { SqlState: PostgresErrorCodes.UniqueViolation })
                return true;

        return false;
    }
}
