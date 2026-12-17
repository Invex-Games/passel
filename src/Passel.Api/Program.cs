using JasperFx;
using Marten;
using Marten.Schema;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authorization;
using Npgsql;
using OpenTelemetry.Trace;
using Passel.Api.Auth;
using Passel.Api.Events;
using Passel.Api.Ids;
using Passel.Api.Items;
using Passel.Api.Json;
using Passel.Api.Users;

var builder = WebApplication.CreateBuilder(args);

builder.AddServiceDefaults();
builder.Services.AddOpenTelemetry().WithTracing(tracing => tracing.AddNpgsql());

// Configuration. The database is the AppHost's "passel" resource, or any connection string by that name.
var connectionString = builder.Configuration.GetConnectionString("passel") ??
                       throw new InvalidOperationException("ConnectionStrings:passel is not set");

var alphabet = builder.Configuration.GetSection(IdOptions.SectionName).Get<IdOptions>()?.Alphabet ??
               throw new InvalidOperationException(
                   $"{IdOptions.SectionName}:{nameof(IdOptions.Alphabet)} is not set: it is a secret outside Development");

builder.Services.AddSingleton(new PublicIds(alphabet));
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
    .AddMarten(options =>
    {
        options.DatabaseSchemaName = "passel";

        options.Schema.For<UserDocument>()
            .DocumentAlias("user")
            .UniqueIndex(UniqueIndexType.DuplicatedField, u => u.DevName!);

        // The feed reads a user's items newest first: the index on the columns (user_id, id) serves it. Setting the
        // duplicated field's index columns is ignored, so the composite index is declared on its own.
        options.Schema.For<ItemDocument>()
            .DocumentAlias("item")
            .Duplicate(i => i.UserId)
            .Index([i => i.UserId, i => i.Id]);

        // Development creates and updates the schema as it runs. Elsewhere the deploy migrates it first.
        options.AutoCreateSchemaObjects = builder.Environment.IsDevelopment()
            ? AutoCreate.CreateOrUpdate
            : AutoCreate.None;
    })
    .UseNpgsqlDataSource()
    .UseLightweightSessions();

builder.Services.AddSingleton<UserAccounts>();
builder.Services.AddSingleton<EventHub>();
builder.Services.AddHostedService<ItemNotificationListener>();

// Authentication: the development scheme, which refuses every request outside Development
builder.Services
    .AddAuthentication(DevAuthenticationHandler.SchemeName)
    .AddScheme<AuthenticationSchemeOptions, DevAuthenticationHandler>(DevAuthenticationHandler.SchemeName, null);

builder.Services.AddAuthorizationBuilder()
    .SetFallbackPolicy(new AuthorizationPolicyBuilder().RequireAuthenticatedUser().Build());

var app = builder.Build();

if (app.Environment.IsDevelopment())
    await app.Services.GetRequiredService<IDocumentStore>().Storage.ApplyAllConfiguredChangesToDatabaseAsync();

app.UseExceptionHandler();
app.UseStatusCodePages();
app.UseAuthentication();
app.UseAuthorization();

app.MapDefaultEndpoints();
app.MapMeEndpoints();
app.MapItemEndpoints();
app.MapEventEndpoints();

app.Run();

/// <summary>The API's entry point, public so the tests can host it.</summary>
public partial class Program;
