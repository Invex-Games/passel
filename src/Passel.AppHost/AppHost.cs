// Passel's local run: `aspire run` (or `dotnet run` on this project) starts every part on this machine except the
// Android app, which runs on the emulator with `flutter run` and reaches the API through 10.0.2.2.

using Passel.AppHost;

var builder = DistributedApplication.CreateBuilder(args);

// PostgreSQL 18, as in production. The data volume keeps items across runs. Aspire names it after this checkout,
// so two checkouts on one machine each get their own database.
var postgres = builder.AddPostgres("postgres")
    .WithImageTag("18")
    .WithDataVolume();

var database = postgres.AddDatabase("passel");

// The API, in Development so it accepts the `Dev <user>` sign-in. It serves every route under /api.
//
// Its http endpoint is on a fixed port, LocalPorts.Api, which every client defaults to. The Android emulator can't
// read Aspire's environment, so a port the AppHost picked would have to be typed into each `flutter run`. Kestrel
// listens on it directly (not through Aspire's proxy), on the loopback address, which the emulator reaches as
// 10.0.2.2. The cost: two `aspire run`s, or `aspire run` and the stub API, can't run at once.
var api = builder
    .AddDotnetProject("api", "../Passel.Api/Passel.Api.csproj", options => options.ExcludeLaunchProfile = true)
    .WithHttpEndpoint(port: LocalPorts.Api, name: "http", isProxied: false)
    .WithHttpsEndpoint(name: "https")
    .WithEnvironment("ASPNETCORE_ENVIRONMENT", "Development")
    .WithHttpHealthCheck("/health")
    .WithReference(database)
    .WaitFor(database);

var apiHttp = api.GetEndpoint("http");

// The web app's Vite dev server. It proxies /api to the API, so the browser sees one origin, as in production
// ([0003]). Its packages come from the workspace's `npm ci` in SetupDevEnvironment, so Aspire installs nothing,
// and it runs on the pinned Node and npm (LocalTools).
builder.AddViteApp("web", "../../apps/web")
    .WithNpm(install: false)
    .WithPinnedNode(builder.AppHostDirectory)
    .WithEndpoint("http", endpoint =>
    {
        endpoint.Port = LocalPorts.Web;
        endpoint.IsProxied = false;
    })
    .WithEnvironment("PASSEL_API_URL", apiHttp)
    .WaitFor(api);

// The extension's `wxt dev`: it writes apps/extension/.output/chrome-mv3-dev, which is loaded unpacked, and serves
// its hot reload on WXT's default port, 3000. The popup calls the API's origin directly, under the host permission
// that WXT_PASSEL_API_URL sets. WXT takes its port from its own configuration, not from Aspire, so it has no
// endpoint here.
builder.AddJavaScriptApp("extension", "../../apps/extension", "dev")
    .WithNpm(install: false)
    .WithPinnedNode(builder.AppHostDirectory)
    .WithEnvironment("WXT_PASSEL_API_URL", apiHttp)
    .WaitFor(api);

builder.Build().Run();
