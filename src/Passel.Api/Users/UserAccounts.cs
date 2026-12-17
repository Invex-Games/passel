using Marten;
using Npgsql;
using Passel.Api.Ids;

namespace Passel.Api.Users;

/// <summary>Finds users, and creates a development user on its first request.</summary>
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
