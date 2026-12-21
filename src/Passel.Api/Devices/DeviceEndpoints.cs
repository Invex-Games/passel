using Microsoft.AspNetCore.Mvc;
using Passel.Api.Auth;
using Passel.Api.Ids;

namespace Passel.Api.Devices;

/// <summary>The <c>DescribeDeviceRequest</c> schema: what the caller's device calls itself, and which client it is.</summary>
public sealed record DescribeDeviceRequest(string? Name, string? Kind);

/// <summary>The <c>PushTokenRequest</c> schema: the caller's device's FCM registration token.</summary>
public sealed record PushTokenRequest(string? Token);

/// <summary>The <c>Device</c> schema.</summary>
public sealed record DeviceResponse(
    string Id,
    string? Name,
    string? Kind,
    DateTimeOffset SignedInAt,
    DateTimeOffset LastSeenAt,
    bool Current,
    bool Push);

/// <summary>The <c>DeviceList</c> schema.</summary>
public sealed record DeviceListResponse(List<DeviceResponse> Devices);

/// <summary>
///     <c>/api/devices</c> (decision 0018): the caller's devices, describing the caller's own, its push token, and
///     signing another device out.
/// </summary>
/// <remarks>
///     The caller's own device is <c>current</c>, never an id: an installation can only describe itself and set its own
///     token, and it doesn't need to know its id to do so. A device id is the installation's session id, encoded like
///     every public id: never the installation id, which is half its refresh tokens and alone enough to sign it out.
/// </remarks>
public static class DeviceEndpoints
{
    /// <summary>The largest request body: 16 KB, as the auth endpoints take.</summary>
    public const long MaxRequestBodyBytes = 16 * 1024;

    /// <summary>The longest device name.</summary>
    public const int MaxNameLength = 64;

    public static void MapDeviceEndpoints(this IEndpointRouteBuilder app)
    {
        var devices = app.MapGroup("/api/devices")
            .WithTags("Devices")
            .WithMetadata(new RequestSizeLimitAttribute(MaxRequestBodyBytes));

        devices.MapGet("", ListDevices).WithName("listDevices");
        devices.MapPut("current", DescribeCurrentDevice).WithName("describeCurrentDevice");
        devices.MapPut("current/push", SetPushToken).WithName("setPushToken");
        devices.MapDelete("current/push", ClearPushToken).WithName("clearPushToken");
        devices.MapDelete("{id}", SignOutDevice).WithName("signOutDevice");
    }

    private static async Task<IResult> ListDevices(
        HttpContext context,
        DeviceStore devices,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        var current = context.User.SessionId();
        var rows = await devices.List(context.User.UserId(), cancellationToken);

        return TypedResults.Ok(new DeviceListResponse(rows.Select(d => ToResponse(d, current, ids)).ToList()));
    }

    private static async Task<IResult> DescribeCurrentDevice(
        HttpContext context,
        DeviceStore devices,
        PublicIds ids,
        CancellationToken cancellationToken)
    {
        if (context.User.SessionId() is not { } sessionId)
            return NoInstallation();

        var (request, problem) = await AuthEndpoints.ReadBody<DescribeDeviceRequest>(context.Request, cancellationToken);

        if (problem is not null)
            return problem;

        var errors = new Dictionary<string, string[]>();
        var name = request.Name?.Trim();

        if (string.IsNullOrEmpty(name) || name.Length > MaxNameLength || name.Any(char.IsControl))
            errors["name"] = [$"The name is required: 1 to {MaxNameLength} characters, with no control characters."];

        if (request.Kind is null || !DeviceKinds.All.Contains(request.Kind))
            errors["kind"] = [$"The kind must be one of {string.Join(", ", DeviceKinds.All)}."];

        if (errors.Count > 0)
            return TypedResults.ValidationProblem(errors);

        var userId = context.User.UserId();

        if (!await devices.Describe(sessionId, userId, name!, request.Kind!, cancellationToken))
            return TypedResults.Unauthorized();

        var row = (await devices.List(userId, cancellationToken)).FirstOrDefault(d => d.SessionId == sessionId);

        return row is null
            ? TypedResults.Unauthorized()
            : TypedResults.Ok(ToResponse(row, sessionId, ids));
    }

    private static async Task<IResult> SetPushToken(
        HttpContext context,
        PushTokens tokens,
        CancellationToken cancellationToken)
    {
        if (context.User.SessionId() is not { } sessionId)
            return NoInstallation();

        var (request, problem) = await AuthEndpoints.ReadBody<PushTokenRequest>(context.Request, cancellationToken);

        if (problem is not null)
            return problem;

        if (!IsToken(request.Token))
            return TypedResults.ValidationProblem(new Dictionary<string, string[]>
            {
                ["token"] =
                [
                    $"The token is required: 1 to {PushTokens.MaxTokenLength} characters from A-Z, a-z, 0-9, '-', '_', ':' and '.'.",
                ],
            });

        return await tokens.Set(sessionId, context.User.UserId(), request.Token!, cancellationToken)
            ? TypedResults.NoContent()
            : TypedResults.Unauthorized();
    }

    private static async Task<IResult> ClearPushToken(
        HttpContext context,
        PushTokens tokens,
        CancellationToken cancellationToken)
    {
        if (context.User.SessionId() is not { } sessionId)
            return NoInstallation();

        await tokens.Clear(sessionId, cancellationToken);

        return TypedResults.NoContent();
    }

    private static async Task<IResult> SignOutDevice(
        string id,
        HttpContext context,
        DeviceStore devices,
        PublicIds ids,
        CancellationToken cancellationToken) =>
        ids.TryDecode(id, out var sessionId) &&
        await devices.SignOut(context.User.UserId(), sessionId, cancellationToken)
            ? TypedResults.NoContent()
            : TypedResults.Problem(statusCode: StatusCodes.Status404NotFound);

    private static DeviceResponse ToResponse(DeviceRow row, Guid? current, PublicIds ids) =>
        new(ids.Encode(row.SessionId), row.Name, row.Kind, row.SignedInAt, row.LastSeenAt, row.SessionId == current,
            row.Push);

    /// <summary>
    ///     An FCM registration token as FCM writes them: no spaces or control characters, which a token copied wrongly
    ///     would bring. The API never looks inside it.
    /// </summary>
    internal static bool IsToken(string? token) =>
        token is { Length: > 0 and <= PushTokens.MaxTokenLength } &&
        token.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_' or ':' or '.');

    /// <summary>The development scheme without a device signs in no installation, so it has no device of its own.</summary>
    private static IResult NoInstallation() =>
        TypedResults.Problem(statusCode: StatusCodes.Status403Forbidden,
            detail: "This needs a device: sign in with Google, or in Development as Dev <user> <device>.");
}
