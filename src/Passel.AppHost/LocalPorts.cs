namespace Passel.AppHost;

/// <summary>
///     The fixed local ports of a run under Aspire. Every client's development default points at <see cref="Api" />,
///     and the docs (README.md, AGENTS.md, docs/api) name all three: change them together.
/// </summary>
internal static class LocalPorts
{
    /// <summary>
    ///     The API's http endpoint. The stub API in packages/core and the Flutter app's stub default to it too, and
    ///     the Android app's debug build defaults to <c>http://10.0.2.2:5080</c>.
    /// </summary>
    public const int Api = 5080;

    /// <summary>The web app's Vite dev server, which proxies /api to the API.</summary>
    public const int Web = 5173;

    /// <summary>The extension's <c>wxt dev</c> server, which the unpacked build connects to for hot reload (WXT's default).</summary>
    public const int Extension = 3000;
}
