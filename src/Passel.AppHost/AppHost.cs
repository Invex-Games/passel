// Passel's local run: `aspire run` (or `dotnet run` on this project) starts every part on this machine.

var builder = DistributedApplication.CreateBuilder(args);

// PostgreSQL 18, as in production. The data volume keeps items across runs. Aspire names it after this checkout,
// so two checkouts on one machine each get their own database.
var postgres = builder.AddPostgres("postgres")
    .WithImageTag("18")
    .WithDataVolume();

var database = postgres.AddDatabase("passel");

// The API, in Development so it accepts the `Dev <user>` sign-in. It serves every route under /api. Its launch
// profile is left out, so the AppHost assigns its ports and parallel runs don't collide; the clients get its address
// from here. The http endpoint is the one the Android emulator uses.
var api = builder
    .AddDotnetProject("api", "../Passel.Api/Passel.Api.csproj", options => options.ExcludeLaunchProfile = true)
    .WithHttpEndpoint(name: "http")
    .WithHttpsEndpoint(name: "https")
    .WithEnvironment("ASPNETCORE_ENVIRONMENT", "Development")
    .WithHttpHealthCheck("/health")
    .WithReference(database)
    .WaitFor(database);

// The clients: PR 6 adds the web app's Vite dev server and the extension's `wxt dev` here, each given the API's
// address from `api.GetEndpoint("http")` (the web app proxies /api to it; the extension's WXT environment carries
// it). The Android app reaches the API's http endpoint through 10.0.2.2 on the emulator.

builder.Build().Run();
