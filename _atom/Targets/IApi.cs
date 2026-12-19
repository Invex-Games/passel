namespace Atom.Targets;

/// <summary>
///     Builds and tests the .NET solution, <c>Passel.slnx</c>: the API, the AppHost, the API's tests and the build's
///     unit tests. The API's tests run PostgreSQL 18 in Docker through Testcontainers, or use the connection string in
///     <c>PASSEL_TEST_POSTGRES</c> when it is set. Neither target needs a secret.
/// </summary>
internal interface IApi : IDevToolsHelper
{
    Target BuildApi =>
        t => t
            .DescribedAs("Builds the API, the AppHost and the tests")
            .Executes(async cancellationToken =>
                await Run("dotnet",
                    ["build", "Passel.slnx", "--configuration", "Release"],
                    cancellationToken: cancellationToken));

    Target TestApi =>
        t => t
            .DescribedAs("Runs the build's unit tests, and the API's integration tests against PostgreSQL 18 in Docker or PASSEL_TEST_POSTGRES")
            .Executes(async cancellationToken =>
                await Run("dotnet",
                    ["test", "--solution", "Passel.slnx", "--configuration", "Release"],
                    cancellationToken: cancellationToken));
}
