using JasperFx.CommandLine;

// JasperFx looks for commands only in assemblies that ask for it
[assembly: JasperFx.JasperFxAssembly]

namespace Passel.Api.Database;

/// <summary>
///     <c>Passel.Api db-migrate</c>: applies the schema as the schema's owner and grants the API's role data access,
///     then exits. The deploy runs it before the API starts (docs/database.md).
/// </summary>
[Description("Applies Passel's schema, add-only, and grants the API's role data access", Name = "db-migrate")]
public sealed class MigrateDatabaseCommand : JasperFxAsyncCommand<NetCoreInput>
{
    public override async Task<bool> Execute(NetCoreInput input)
    {
        // The built host is never started, so neither Kestrel nor the hosted services run
        using var host = input.BuildHost();

        await host.Services.GetRequiredService<DatabaseMigrator>().MigrateAsync(CancellationToken.None);

        return true;
    }
}
