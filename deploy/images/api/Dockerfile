# syntax=docker/dockerfile:1
#
# The API, ghcr.io/invex-games/passel-api. The same image runs the API and its db-migrate command
# (docs/database.md). Build it from the repository's root, as the PublishImages target does:
#
#   docker build -f deploy/images/api/Dockerfile --build-arg VERSION=<semver> --build-arg REVISION=<commit> .

FROM mcr.microsoft.com/dotnet/sdk:11.0-resolute AS build

ARG VERSION=0.0.0-local
ARG REVISION=unknown

WORKDIR /src

# Restore on its own layer, so a change to the code alone reuses the packages. For the image's own platform only: a
# portable publish would carry SkiaSharp's native library for every other one
COPY global.json Directory.Build.props Directory.Packages.props ./
COPY src/Passel.Api/Passel.Api.csproj src/Passel.Api/
COPY src/Passel.ServiceDefaults/Passel.ServiceDefaults.csproj src/Passel.ServiceDefaults/
RUN dotnet restore src/Passel.Api/Passel.Api.csproj --use-current-runtime

COPY src/Passel.Api/ src/Passel.Api/
COPY src/Passel.ServiceDefaults/ src/Passel.ServiceDefaults/

# The version is the one the API reports at /api/health, which the smoke test compares with the deployed one
RUN dotnet publish src/Passel.Api/Passel.Api.csproj \
        --configuration Release \
        --no-restore \
        --use-current-runtime \
        --self-contained false \
        --output /app \
        -p:UseAppHost=false \
        -p:Version="$VERSION" \
        -p:SourceRevisionId="$REVISION"

# The files directory, created here because the runtime image has no shell. A new named volume mounted on it takes
# its owner and mode from the image, so the API's user owns it without an init container
RUN mkdir -p /files

# Chiselled Ubuntu: no shell, no package manager, and a non-root user (app, 1654) by default. The extra variant has
# ICU and time zone data
FROM mcr.microsoft.com/dotnet/aspnet:11.0-resolute-chiseled-extra

ARG VERSION=0.0.0-local
ARG REVISION=unknown

WORKDIR /app
COPY --from=build /app ./
COPY --from=build --chown=1654:1654 --chmod=700 /files /var/lib/passel/files

USER 1654:1654
EXPOSE 8080

# The compose file's health check runs this too; here it covers a plain docker run
HEALTHCHECK --interval=10s --timeout=6s --start-period=30s --retries=6 CMD ["dotnet", "Passel.Api.dll", "healthcheck"]

ENTRYPOINT ["dotnet", "Passel.Api.dll"]

LABEL org.opencontainers.image.source="https://github.com/Invex-Games/passel" \
      org.opencontainers.image.url="https://github.com/Invex-Games/passel" \
      org.opencontainers.image.documentation="https://github.com/Invex-Games/passel/blob/main/docs/deploying.md" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.title="passel-api" \
      org.opencontainers.image.description="The Passel API, and its db-migrate command" \
      org.opencontainers.image.version="$VERSION" \
      org.opencontainers.image.revision="$REVISION"
