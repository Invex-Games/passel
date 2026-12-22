namespace Passel.Api.Files;

/// <summary>The <c>Thumbnails</c> configuration section: what making thumbnails may cost the server (decision 0019).</summary>
public sealed class ThumbnailOptions
{
    public const string SectionName = "Thumbnails";

    /// <summary>How many are made at once, of all users: never more than one of the same user's.</summary>
    public int AtOnce { get; set; } = 2;

    /// <summary>How many of one user's may be on their way, the one being made included. A page of the feed is 100 items.</summary>
    public int MaxWaiting { get; set; } = 100;

    /// <summary>How long one may take. The largest images take one to two seconds.</summary>
    public TimeSpan Timeout { get; set; } = TimeSpan.FromSeconds(20);

    /// <summary>
    ///     The memory one may use: 384 MB, without the image's own file, which is mapped. The largest images need about
    ///     300 MB (<see cref="ThumbnailImage.MaxDecodedPixels" />).
    /// </summary>
    public long MaxMemoryBytes { get; set; } = 384L * 1024 * 1024;
}
