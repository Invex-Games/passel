using JasperFx;
using Marten;
using Microsoft.AspNetCore.Authorization;
using Npgsql;
using OpenTelemetry.Trace;
using Passel.Api;
using Passel.Api.Auth;
using Passel.Api.ClientErrors;
using Passel.Api.Database;
using Passel.Api.Devices;
using Passel.Api.Events;
using Passel.Api.Files;
using Passel.Api.Health;
using Passel.Api.Ids;
using Passel.Api.Items;
using Passel.Api.Limits;
using Passel.Api.Logging;
using Passel.Api.Push;
using Passel.Api.Json;
using Passel.Api.Users;

// One image's thumbnail, in a process of its own that the API starts (ThumbnailProcess). Before anything else too
if (args is [ThumbnailCommand.Name, var image])
    return ThumbnailCommand.Run(image);

// The container's health check, before anything else: it builds no host and needs no configuration
if (args is [HealthCheckCommand.Name])
{
    // It needs no secrets, but Docker starts it with the API's environment
    ProcessSecrets.Hide();

    return await HealthCheckCommand.RunAsync(Environment.GetEnvironmentVariable("ASPNETCORE_HTTP_PORTS"), Console.Error);
}

var builder = WebApplication.CreateBuilder(args);

// Not in Development, where it would keep a debugger out too
if (!builder.Environment.IsDevelopment())
    ProcessSecrets.Hide();

// A command when the first argument names one, such as db-migrate (docs/database.md). Settings, which start with "-"
// (as the test host passes them) or are key=value, run the API
var command = args is [var first, ..] && !first.StartsWith('-') && !first.Contains('=') ? first : null;

builder.AddServiceDefaults();
builder.Services.AddOpenTelemetry().WithTracing(tracing => tracing.AddNpgsql());

// Configuration. The database is the AppHost's "passel" resource, or any connection string by that name.
var connectionString = builder.Configuration.GetConnectionString("passel") ??
                       throw new InvalidOperationException("ConnectionStrings:passel is not set");

// The commands don't serve requests, so they run without the alphabet
var alphabet = builder.Configuration.GetSection(IdOptions.SectionName).Get<IdOptions>()?.Alphabet;

if (alphabet is null && command is null)
    throw new InvalidOperationException(
        $"{IdOptions.SectionName}:{nameof(IdOptions.Alphabet)} is not set: it is a secret outside Development");

builder.Services.AddSingleton(_ => new PublicIds(alphabet ??
                                                 throw new InvalidOperationException(
                                                     $"{IdOptions.SectionName}:{nameof(IdOptions.Alphabet)} is not set")));
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddSingleton<IdGenerator>();
builder.Services.Configure<EventOptions>(builder.Configuration.GetSection(EventOptions.SectionName));

// JSON as the contract writes it: camelCase, nulls included, `kind` anywhere in a request, timestamps in ms and Z
builder.Services.ConfigureHttpJsonOptions(options =>
{
    options.SerializerOptions.AllowOutOfOrderMetadataProperties = true;
    options.SerializerOptions.Converters.Add(new TimestampConverter());
});

builder.Services.AddProblemDetails();

// Storage: Marten documents on PostgreSQL, through one data source that the event listener shares
builder.Services.AddSingleton(_ => NpgsqlDataSource.Create(connectionString));

builder.Services
    .AddMarten(options => PasselStore.Configure(options, builder.Environment.IsDevelopment()))
    .UseNpgsqlDataSource()
    .UseLightweightSessions();

// The schema: Development applies it at startup, below. Elsewhere db-migrate applies it, and the API checks it first
builder.Services.Configure<DatabaseOptions>(builder.Configuration.GetSection(DatabaseOptions.SectionName));
builder.Services.AddSingleton<DatabaseMigrator>();

if (!builder.Environment.IsDevelopment())
    builder.Services.AddHostedService<DatabaseSchemaCheck>();

// How many items a user may keep (decision 0020)
builder.Services.Configure<ItemOptions>(builder.Configuration.GetSection(ItemOptions.SectionName));
builder.Services.AddSingleton<ItemLimit>();

// The client's address, for the per-address limits: behind Caddy, the last X-Forwarded-For hop
builder.Services.Configure<ClientAddressOptions>(builder.Configuration.GetSection(ClientAddressOptions.SectionName));
builder.Services.AddSingleton<ClientAddress>();

// Sends and uploads per user (decisions 0017 and 0019), and sign-in and refresh per client address
builder.Services.Configure<RateLimitOptions>(builder.Configuration.GetSection(RateLimitOptions.SectionName));
builder.Services.AddSingleton<SendLimiter>();
builder.Services.AddSingleton<UploadLimiter>();
builder.Services.AddSingleton<AuthLimiter>();

// Client error reports (decision 0011): rate limited per client address and in all
builder.Services.Configure<ClientErrorOptions>(builder.Configuration.GetSection(ClientErrorOptions.SectionName));
builder.Services.AddSingleton<ClientErrorLimiter>();

// The signup cap and its allow list (decision 0006), read once: a change takes a restart
builder.Services.AddSingleton(SignupOptions.Read(builder.Configuration));
builder.Services.AddSingleton<UserAccounts>();
builder.Services.AddSingleton<AccountDeletion>();
builder.Services.AddSingleton<EventHub>();
builder.Services.AddHostedService<ItemNotificationListener>();

// Files (decision 0019): the bytes on the server's disk, their records in the database, and the sweep that deletes what
// neither needs any more
builder.Services.Configure<FileStoreOptions>(builder.Configuration.GetSection(FileStoreOptions.SectionName));
builder.Services.AddSingleton<FileStorage>();
builder.Services.AddSingleton<StoredFiles>();
builder.Services.AddSingleton<UploadsInProgress>();
builder.Services.AddSingleton<DiskSpace>();
builder.Services.AddSingleton<FileUploads>();
builder.Services.AddSingleton<ExportsInProgress>();
builder.Services.AddSingleton<FileExports>();
builder.Services.AddHostedService<FileSweeper>();

// Their thumbnails, each made in a process of its own
builder.Services.Configure<ThumbnailOptions>(builder.Configuration.GetSection(ThumbnailOptions.SectionName));
builder.Services.AddSingleton<ThumbnailProcess>();
builder.Services.AddSingleton<Thumbnails>();

// How long the API, when it is stopped, waits for the requests still running. A transfer over a slow connection can take
// far longer, and nobody reaches the API meanwhile, so it is cut off well before Docker would kill the API (30 seconds
// in deploy/server/compose.yaml). The client starts it again
builder.Services.Configure<HostOptions>(options => options.ShutdownTimeout = TimeSpan.FromSeconds(10));

// Devices and their push tokens, and push through FCM (decisions 0012 and 0018). Without a key push is off and the API
// runs as before
builder.Services.AddSingleton<DeviceStore>();
builder.Services.AddSingleton<PushTokens>();

var fcm = builder.Configuration.GetSection(FcmOptions.SectionName).Get<FcmOptions>() ?? new();
var pushOn = command is null && !string.IsNullOrWhiteSpace(fcm.ServiceAccountKey);
string? pushProblem = null;

// A key that can't be read turns push off, with an Error, rather than stop the API: .env is shared by every release,
// so a rollback would fail the same way
if (pushOn)
{
    try
    {
        FcmClient.Check(fcm.ServiceAccountKey!, fcm.Endpoint, builder.Environment.IsDevelopment());
    }
    catch (InvalidOperationException ex)
    {
        pushProblem = ex.Message;
        pushOn = false;
    }
}

if (pushOn)
{
    var key = fcm.ServiceAccountKey!;

    builder.Services.AddSingleton(sp => new FcmClient(key,
        fcm.Endpoint,
        new HttpClient(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(15) })
        {
            Timeout = TimeSpan.FromSeconds(15),
        },
        builder.Environment.IsDevelopment(),
        sp.GetRequiredService<TimeProvider>(),
        sp.GetRequiredService<ILogger<FcmClient>>()));
}

builder.Services.AddSingleton(sp => new PushQueue(pushOn, sp.GetRequiredService<ILogger<PushQueue>>(), pushProblem));
builder.Services.AddHostedService<PushDispatcher>();

// Authentication: Passel's own Bearer tokens, from Google sign-in, and the development scheme in Development only.
// Outside Development the API refuses to start without its signing key
builder.AddPasselAuthentication(serving: command is null);

builder.Services.AddAuthorizationBuilder()
    .SetFallbackPolicy(new AuthorizationPolicyBuilder().RequireAuthenticatedUser().Build());

var app = builder.Build();

// Not before a command: db-migrate applies the schema add-only, and db-patch must see the database as it is
if (app.Environment.IsDevelopment() && command is null)
    await app.Services.GetRequiredService<IDocumentStore>().Storage.ApplyAllConfiguredChangesToDatabaseAsync();

// First, so it logs the status the client got, after the exception handler has turned a throw into a 500
app.UseRequestLogging();
app.UseExceptionHandler();
app.UseStatusCodePages();
app.UseAuthentication();
app.UseAuthorization();

app.MapDefaultEndpoints();
app.MapHealthEndpoints();
app.MapAuthEndpoints();
app.MapMeEndpoints();
app.MapItemEndpoints();
app.MapFileEndpoints();
app.MapEventEndpoints();
app.MapDeviceEndpoints();
app.MapClientErrorEndpoints();

// db-migrate, which the deploy runs before the API starts, and JasperFx's own commands
if (command is not null)
    return await app.RunJasperFxCommands(args);

await app.RunAsync();

return 0;

/// <summary>The API's entry point, public so the tests can host it.</summary>
public partial class Program;
