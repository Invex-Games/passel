// Passel's local run: `aspire run` (or `dotnet run` on this project) starts every part on this machine.

var builder = DistributedApplication.CreateBuilder(args);

// PostgreSQL 18, as in production. The data volume keeps items across runs.
var postgres = builder.AddPostgres("postgres")
    .WithImageTag("18")
    .WithDataVolume("passel-postgres-18");

var database = postgres.AddDatabase("passel");

// The API, in Development so it accepts the `Dev <user>` sign-in. It serves every route under /api.
var api = builder.AddDotnetProject("api", "../Passel.Api/Passel.Api.csproj")
    .WithReference(database)
    .WaitFor(database);

// The clients: PR 6 adds the web app's Vite dev server and the extension's `wxt dev` here, each given the API's
// address from `api.GetEndpoint("http")` (the web app proxies /api to it; the extension's WXT environment carries
// it). The Android app reaches the API's http endpoint through 10.0.2.2 on the emulator.

builder.Build().Run();
