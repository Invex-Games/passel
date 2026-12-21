using Marten;
using Passel.Api.Events;

namespace Passel.Api.Users;

/// <summary>
///     Deletes an account at once, with everything stored for it (decision 0010). Only the backups keep a copy, for
///     up to 90 days (decision 0009).
/// </summary>
/// <remarks>
///     <para>
///         One transaction deletes the user's row, and the foreign keys on <c>user_id</c>, all <c>ON DELETE CASCADE</c>,
///         delete the rest in the same statement: the items, the installations with their refresh-token hashes, and the
///         Android devices' push tokens.
///         The same keys refuse an item or an installation written for the user once it is gone, so a send or a
///         sign-in that was already under way when the account was deleted can't leave anything behind. The
///         transaction also notifies every API instance, which ends the user's open event streams.
///     </para>
///     <para>
///         <b>What comes later plugs in here.</b> A table of something per user declares its <c>user_id</c> as a
///         foreign key to the user with <c>ON DELETE CASCADE</c>, as the items, installations and push tokens do, and
///         goes with the account without a change to this class. Files keep their bytes outside
///         PostgreSQL, where no transaction reaches: their rows go with the account like the rest, and the bytes are
///         deleted after the commit, at the marked step in <see cref="Delete" />.
///     </para>
///     <para>
///         The signup cap counts the accounts that exist, so the place frees up once this commits (decision 0006),
///         and signing in again with the same Google account creates a new, empty account, if there is room.
///     </para>
/// </remarks>
public sealed class AccountDeletion(IDocumentStore store, ILogger<AccountDeletion> logger)
{
    /// <summary>Deletes the user's account and everything in it. Deleting one that is already gone does nothing.</summary>
    public async Task Delete(Guid userId, CancellationToken cancellationToken)
    {
        await using (var session = store.LightweightSession())
        {
            session.Delete<UserDocument>(userId);
            session.QueueNotification(new(ItemNotification.AccountDeleted, userId, Guid.Empty));
            await session.SaveChangesAsync(cancellationToken);
        }

        // Files, when they arrive: delete the user's stored bytes here, after the commit

        // Nothing about who: the log is kept 14 days and says nothing about the person
        logger.LogInformation("Deleted an account");
    }
}
