<#
.SYNOPSIS
    Sets up a Windows machine to build and test Passel. The twin of eng/bootstrap.sh.

.DESCRIPTION
    Runs on Windows PowerShell 5.1 and PowerShell 7. Running it again changes nothing.

     1. Installs the .NET SDK that global.json names into ~/.dotnet, when no installed SDK satisfies it.
     2. Restores the repository's .NET tools (Atom and the Aspire CLI).
     3. Runs `dotnet atom SetupDevEnvironment`, which installs the pinned Node, npm and Flutter into
        $env:PASSEL_TOOLS_DIR (default: .tools\ in the repository) where needed, and reports every tool's version.
     4. Prints the line that puts those tools on your PATH, if any are missing from it.

    Environment: PASSEL_TOOLS_DIR, PASSEL_SETUP_MOBILE (0 skips Flutter), DOTNET_INSTALL_DIR (default ~/.dotnet).
    Extra arguments are passed on to `dotnet atom SetupDevEnvironment`.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File eng/bootstrap.ps1
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

# Windows PowerShell 5.1 doesn't offer TLS 1.2 by default
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$root = Split-Path -Parent $PSScriptRoot
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_NOLOGO = '1'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'

function Write-Step([string] $message) {
    Write-Host ''
    Write-Host "==> $message"
}

# `dotnet --version` fails in the repository when no installed SDK satisfies global.json.
# Native stderr must not become a terminating error on 5.1, so the preference is relaxed here.
function Test-Sdk([string] $dotnet) {
    if (-not $dotnet -or -not (Test-Path $dotnet)) { return $false }
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $dotnet --version *> $null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        $ErrorActionPreference = $previous
    }
}

function Invoke-Native([string] $file, [string[]] $arguments) {
    & $file @arguments
    if ($LASTEXITCODE -ne 0) { throw "$file $($arguments -join ' ') failed with exit code $LASTEXITCODE" }
}

Push-Location $root
try {
    # ---- 1. The .NET SDK -------------------------------------------------------------------------------------

    $sdkVersion = (Get-Content (Join-Path $root 'global.json') -Raw | ConvertFrom-Json).sdk.version
    if ($env:DOTNET_INSTALL_DIR) { $dotnetHome = $env:DOTNET_INSTALL_DIR } else { $dotnetHome = Join-Path $HOME '.dotnet' }
    $homeDotnet = Join-Path $dotnetHome 'dotnet.exe'
    $dotnetDir = $null

    $pathDotnet = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($pathDotnet -and (Test-Sdk $pathDotnet.Path)) {
        Write-Step ".NET SDK satisfies global.json ($($pathDotnet.Path))"
    }
    elseif (Test-Sdk $homeDotnet) {
        $dotnetDir = $dotnetHome
        Write-Step ".NET SDK satisfies global.json ($dotnetHome)"
    }
    else {
        Write-Step "Installing .NET SDK $sdkVersion into $dotnetHome"
        $installer = Join-Path ([IO.Path]::GetTempPath()) 'dotnet-install.ps1'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://dot.net/v1/dotnet-install.ps1' -OutFile $installer
        & $installer -Version $sdkVersion -InstallDir $dotnetHome -NoPath
        Remove-Item $installer -Force
        $dotnetDir = $dotnetHome
    }

    if ($dotnetDir) {
        $env:DOTNET_ROOT = $dotnetDir
        $env:PATH = "$dotnetDir;$env:PATH"
    }

    # ---- 2. .NET tools ---------------------------------------------------------------------------------------

    Write-Step 'Restoring .NET tools'
    Invoke-Native 'dotnet' @('tool', 'restore')

    # ---- 3. Node, npm, Flutter and packages ------------------------------------------------------------------

    Write-Step 'Running SetupDevEnvironment'
    Invoke-Native 'dotnet' (@('atom', 'SetupDevEnvironment') + $args)

    # ---- 4. The PATH -----------------------------------------------------------------------------------------

    if ($env:PASSEL_TOOLS_DIR) { $toolsDir = $env:PASSEL_TOOLS_DIR } else { $toolsDir = Join-Path $root '.tools' }
    $pathsFile = Join-Path $toolsDir 'paths.txt'

    $wanted = @()
    if ($dotnetDir) { $wanted += $dotnetDir }
    if (Test-Path $pathsFile) { $wanted += @(Get-Content $pathsFile | Where-Object { $_ }) }

    # Compare against the PATH a new terminal would get, not this process's
    $persisted = @(([Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
            [Environment]::GetEnvironmentVariable('Path', 'User')).Split(';') |
        Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') })
    $missing = @($wanted | Select-Object -Unique | Where-Object { $persisted -notcontains $_.TrimEnd('\') })

    if ($missing.Count -eq 0) {
        Write-Step 'Every tool is already on the PATH'
    }
    else {
        $joined = $missing -join ';'
        Write-Step 'Add the tools to your user PATH (then open a new terminal):'
        Write-Host "  [Environment]::SetEnvironmentVariable('Path', '$joined;' + [Environment]::GetEnvironmentVariable('Path', 'User'), 'User')"
        if ($dotnetDir) {
            Write-Host "  [Environment]::SetEnvironmentVariable('DOTNET_ROOT', '$dotnetDir', 'User')"
        }
    }

    Write-Step 'Bootstrap complete'
}
finally {
    Pop-Location
}
