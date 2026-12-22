namespace Passel.Api.Files;

/// <summary>
///     The answers to an upload that wasn't kept. The three a client must tell apart have a status and a <c>type</c> of
///     their own.
/// </summary>
public static class FileProblems
{
    /// <summary>The file is over the largest size: 413.</summary>
    public const string TooLargeType = "https://passel.link/problems/file-too-large";

    /// <summary>The user's own storage is full: 409, since deleting a file makes room.</summary>
    public const string QuotaFullType = "https://passel.link/problems/storage-full";

    /// <summary>The server's disk is nearly full: 507, which nothing the user does changes.</summary>
    public const string DiskLowType = "https://passel.link/problems/server-storage-full";

    public static IResult For(UploadFailure failure, FileStoreOptions options) => failure switch
    {
        UploadFailure.TooLarge => TypedResults.Problem(statusCode: StatusCodes.Status413RequestEntityTooLarge,
            type: TooLargeType, title: "The file is too large",
            detail: $"A file can be at most {Size(options.MaxFileBytes)}."),

        UploadFailure.QuotaFull => TypedResults.Problem(statusCode: StatusCodes.Status409Conflict, type: QuotaFullType,
            title: "Your storage is full",
            detail: $"Your files can add up to at most {Size(options.MaxUserBytes)}. Delete some to make room for this one."),

        UploadFailure.DiskLow => TypedResults.Problem(statusCode: StatusCodes.Status507InsufficientStorage,
            type: DiskLowType, title: "Passel can't take files right now",
            detail: "Passel's server is short of space. Links and notes still work. Try the file again later."),

        UploadFailure.Stalled => TypedResults.Problem(statusCode: StatusCodes.Status408RequestTimeout,
            detail: "The upload stopped arriving. Upload the file again from the start."),

        UploadFailure.Broken => TypedResults.Problem(statusCode: StatusCodes.Status400BadRequest,
            detail: "The upload ended early. Upload the file again from the start."),

        UploadFailure.AccountGone => TypedResults.Unauthorized(),

        _ => throw new ArgumentOutOfRangeException(nameof(failure), failure, null),
    };

    private static string Size(long bytes) =>
        bytes % (1024 * 1024 * 1024) == 0 ? $"{bytes >> 30} GB" : $"{bytes >> 20} MB";
}
