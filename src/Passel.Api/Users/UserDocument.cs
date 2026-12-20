namespace Passel.Api.Users;

/// <summary>A user, keyed by a version 7 Guid.</summary>
public sealed class UserDocument
{
    public Guid Id { get; set; }

    /// <summary>
    ///     The development user name this user signs in with, or null for a user from another sign-in. Unique, so
    ///     two first requests with the same name can't make two users.
    /// </summary>
    public string? DevName { get; set; }

    /// <summary>
    ///     The issuer of the sign-in this user is keyed by, such as https://accounts.google.com, or null for a
    ///     development user. Unique with <see cref="Subject" /> (decision 0005: never by email).
    /// </summary>
    public string? Issuer { get; set; }

    /// <summary>The issuer's own id for the user (the ID token's sub), or null for a development user.</summary>
    public string? Subject { get; set; }

    /// <summary>The name to show.</summary>
    public string? Name { get; set; }

    public DateTimeOffset CreatedAt { get; set; }
}

/// <summary>The <c>User</c> schema of the contract.</summary>
public sealed record UserResponse(string Id, string? Name);
