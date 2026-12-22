namespace Passel.Api.Files;

/// <summary>The <c>Files</c> configuration section: where files are kept, and their limits (decisions 0017 and 0019).</summary>
public sealed class FileStoreOptions
{
    public const string SectionName = "Files";

    /// <summary>
    ///     The directory the bytes are kept in: the <c>files</c> volume in production, or a path from the content root
    ///     in Development. It must be on one local file system, since a finished upload is renamed into place.
    /// </summary>
    public string Root { get; set; } = "";

    /// <summary>The largest file: 100 MB (decision 0017).</summary>
    public long MaxFileBytes { get; set; } = 100L * 1024 * 1024;

    /// <summary>What one user's files may add up to, uploads not sent yet included: 1 GB (decision 0017).</summary>
    public long MaxUserBytes { get; set; } = 1024L * 1024 * 1024;

    /// <summary>
    ///     The free space an upload must leave on the disk: 5 GB unless set. The database is on the same disk, and
    ///     stops when it is full.
    /// </summary>
    public long MinFreeBytes { get; set; } = 5L * 1024 * 1024 * 1024;

    /// <summary>
    ///     How long an upload waits to be sent. Short, because it counts towards the user's quota and the user can't see
    ///     it: one whose response was lost would otherwise hold its room for as long.
    /// </summary>
    public TimeSpan UnsentLifetime { get; set; } = TimeSpan.FromHours(1);

    /// <summary>How often <see cref="FileSweeper" /> runs.</summary>
    public TimeSpan SweepInterval { get; set; } = TimeSpan.FromMinutes(15);

    /// <summary>
    ///     How long an upload may go without a byte before it is given up, and an export of files without its client
    ///     taking any.
    /// </summary>
    public TimeSpan IdleTimeout { get; set; } = TimeSpan.FromMinutes(2);
}
