namespace Passel.Api.Items;

/// <summary>The contract's rules for a send. Lengths are UTF-16 code units, which is what <see cref="string.Length" /> counts.</summary>
public static class SendItemValidation
{
    public const int MaxTextLength = 65_536;
    public const int MaxUrlLength = 2_048;
    public const int MaxTitleLength = 256;
    public const int MaxNameLength = 255;

    /// <summary>The messages for each field that breaks a rule, keyed by the field's JSON name. Empty when valid.</summary>
    public static Dictionary<string, string[]> Validate(SendItemRequest request)
    {
        var errors = new Dictionary<string, string[]>();

        switch (request)
        {
            case SendNoteRequest note:
                if (string.IsNullOrWhiteSpace(note.Text))
                    errors["text"] = ["The note's text must not be empty or whitespace only."];
                else if (note.Text.Length > MaxTextLength)
                    errors["text"] = [$"The note's text must be at most {MaxTextLength:N0} characters."];
                else if (note.Text.Contains('\0'))
                    // PostgreSQL can't store U+0000 in text or jsonb
                    errors["text"] = ["The note's text must not contain the null character (U+0000)."];

                break;

            case SendLinkRequest link:
                if (link.Url?.Length > MaxUrlLength)
                    errors["url"] = [$"The URL must be at most {MaxUrlLength:N0} characters."];
                else if (string.IsNullOrEmpty(link.Url) || !IsHttpUrl(link.Url))
                    errors["url"] = ["The URL must be an absolute http or https URL."];

                if (link.Title is not null)
                {
                    if (string.IsNullOrWhiteSpace(link.Title))
                        errors["title"] = ["The title must not be empty or whitespace only; send null for none."];
                    else if (link.Title.Length > MaxTitleLength)
                        errors["title"] = [$"The title must be at most {MaxTitleLength} characters."];
                    else if (link.Title.Contains('\0'))
                        errors["title"] = ["The title must not contain the null character (U+0000)."];
                }

                break;

            case SendFileRequest file:
                if (string.IsNullOrEmpty(file.UploadId))
                    errors["uploadId"] = ["The upload's id is required: upload the file first, with POST /api/uploads."];

                if (string.IsNullOrWhiteSpace(file.Name))
                    errors["name"] = ["The file's name must not be empty or whitespace only."];
                else if (file.Name.Length > MaxNameLength)
                    errors["name"] = [$"The file's name must be at most {MaxNameLength} characters."];
                else if (file.Name is "." or ".." || file.Name.Any(c => c is '/' or '\\' || char.IsControl(c)))
                    errors["name"] = ["The file's name must be a name, not a path: no /, \\ or control characters."];

                break;
        }

        return errors;
    }

    /// <summary>
    ///     An absolute http or https URL with a host. <see cref="Uri.TryCreate(string, UriKind, out Uri)" /> forgives
    ///     surrounding whitespace, but the URL is stored exactly as sent, so whitespace there is refused.
    /// </summary>
    private static bool IsHttpUrl(string url) =>
        url.Trim().Length == url.Length &&
        !url.Contains('\0') &&
        Uri.TryCreate(url, UriKind.Absolute, out var uri) &&
        (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps) &&
        !string.IsNullOrEmpty(uri.Host);
}
