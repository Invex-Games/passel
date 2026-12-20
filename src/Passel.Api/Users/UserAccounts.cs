using Marten;
using Npgsql;
using Passel.Api.Ids;

namespace Passel.Api.Users;

/// <summary>Finds users, creates a development user on its first request, and a Google user on its first sign-in.</summary>
public sealed class UserAccounts(IDocumentStore store, IdGenerator idGenerator, ILogger<UserAccounts> logger)
{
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
    ///     the issuer's.
    /// </summary>
    public async Task<UserDocument> FindOrCreateSignedInUser(Auth.GoogleIdentity identity,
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
    ///     Creates the account. Only a new account comes here: an existing one always signs in (decision 0006).
    /// </summary>
    /// <remarks>
    ///     The signup cap (decision 0006) belongs here: one transaction that takes the advisory lock, counts the
    ///     accounts, and inserts only below the cap or for an allow-listed subject.
    /// </remarks>
    private async Task<UserDocument> CreateSignedInUser(Auth.GoogleIdentity identity, CancellationToken cancellationToken)
    {
        var (id, createdAt) = idGenerator.Next();

        var user = new UserDocument
        {
            Id = id,
            Issuer = identity.Issuer,
            Subject = identity.Subject,
            Name = identity.Name,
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
            logger.LogDebug("Another process created the user for this sign-in first");

            return await FindSignedInUser(identity, cancellationToken) ??
                   throw new InvalidOperationException("The user for a sign-in vanished after a conflict", ex);
        }

        // Never the subject or the name: the log is kept 14 days and says nothing about who signed up
        logger.LogInformation("Created a user for a new sign-in");

        return user;
    }

    private async Task<UserDocument> KeepNameCurrent(UserDocument user, string? name, CancellationToken cancellationToken)
    {
        if (name is null || name == user.Name)
            return user;

        user.Name = name;

        await using var session = store.LightweightSession();
        session.Update(user);
        await session.SaveChangesAsync(cancellationToken);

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
