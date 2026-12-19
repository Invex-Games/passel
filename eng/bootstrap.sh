#!/usr/bin/env bash
# Sets up a machine to build and test Passel. Run it from anywhere, as `bash eng/bootstrap.sh`; running it again
# changes nothing. eng/bootstrap.ps1 is its Windows twin.
#
#  1. Installs the .NET SDK that global.json names into ~/.dotnet, when no installed SDK satisfies it.
#  2. Restores the repository's .NET tools (Atom and the Aspire CLI).
#  3. Runs `dotnet atom SetupDevEnvironment`, which installs the pinned Node, npm and Flutter into
#     $PASSEL_TOOLS_DIR (default: .tools/ in the repository) where needed, and reports every tool's version.
#  4. Makes those tools reachable on the PATH.
#
# Environment:
#   PASSEL_TOOLS_DIR      where tools are installed (default: <repo>/.tools)
#   PASSEL_SETUP_MOBILE   0 skips Flutter
#   DOTNET_INSTALL_DIR    where the .NET SDK is installed when one is needed (default: ~/.dotnet)
#
# Extra arguments are passed on to `dotnet atom SetupDevEnvironment`.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1

log() { printf '\n==> %s\n' "$*"; }

# ---- 0. System libraries -----------------------------------------------------------------------------------------

# Node's Linux builds need libatomic.so.1, which a bare ubuntu:24.04 doesn't have (the devcontainers base image does)
if [ "$(uname -s)" = "Linux" ] && ! ldconfig -p 2>/dev/null | grep -q 'libatomic\.so\.1'; then
    if command -v apt-get >/dev/null 2>&1; then
        if [ "$(id -u)" -eq 0 ]; then
            sudo_cmd=()
        elif sudo -n true 2>/dev/null; then
            sudo_cmd=(sudo -n)
        else
            echo "libatomic1 is missing and this user can't install it: run 'sudo apt-get install -y libatomic1'" >&2
            exit 1
        fi
        log "Installing libatomic1, which Node needs"
        "${sudo_cmd[@]}" apt-get install -y -qq libatomic1 >/dev/null ||
            { "${sudo_cmd[@]}" apt-get update -qq && "${sudo_cmd[@]}" apt-get install -y -qq libatomic1 >/dev/null; }
    else
        echo "libatomic.so.1 is missing: install it with your package manager (Node needs it)" >&2
        exit 1
    fi
fi

# ---- 1. The .NET SDK ---------------------------------------------------------------------------------------------

sdk_version="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' global.json | head -n 1)"
dotnet_home="${DOTNET_INSTALL_DIR:-$HOME/.dotnet}"
dotnet_dir=""

# `dotnet --version` fails in this directory when no installed SDK satisfies global.json
sdk_ok() { [ -x "$1" ] && "$1" --version >/dev/null 2>&1; }

if command -v dotnet >/dev/null 2>&1 && sdk_ok "$(command -v dotnet)"; then
    log ".NET SDK $(dotnet --version) satisfies global.json ($(command -v dotnet))"
elif sdk_ok "$dotnet_home/dotnet"; then
    dotnet_dir="$dotnet_home"
    log ".NET SDK $("$dotnet_home/dotnet" --version) satisfies global.json ($dotnet_home)"
else
    log "Installing .NET SDK $sdk_version into $dotnet_home"
    installer="$(mktemp)"
    curl -fsSL --retry 3 https://dot.net/v1/dotnet-install.sh -o "$installer"
    bash "$installer" --version "$sdk_version" --install-dir "$dotnet_home" --no-path
    rm -f "$installer"
    dotnet_dir="$dotnet_home"
fi

if [ -n "$dotnet_dir" ]; then
    export DOTNET_ROOT="$dotnet_dir"
    export PATH="$dotnet_dir:$PATH"
fi

# ---- 2. .NET tools -----------------------------------------------------------------------------------------------

log "Restoring .NET tools"
dotnet tool restore

# ---- 3. Node, npm, Flutter and packages --------------------------------------------------------------------------

log "Running SetupDevEnvironment"
dotnet atom SetupDevEnvironment "$@"

# ---- 4. The PATH -------------------------------------------------------------------------------------------------

tools_dir="${PASSEL_TOOLS_DIR:-$root/.tools}"
path_dirs=()
[ -n "$dotnet_dir" ] && path_dirs+=("$dotnet_dir")
if [ -f "$tools_dir/paths.txt" ]; then
    while IFS= read -r dir; do
        [ -n "$dir" ] && path_dirs+=("$dir")
    done <"$tools_dir/paths.txt"
fi

# Only the directories that aren't on the PATH already
missing=()
for dir in "${path_dirs[@]}"; do
    case ":$PATH:" in
        *":$dir:"*) ;;
        *) missing+=("$dir") ;;
    esac
done
# A directory added above for this script's own use still counts as missing for the caller
[ -n "$dotnet_dir" ] && missing=("$dotnet_dir" "${missing[@]}")
path_line=""
for dir in "${missing[@]}"; do
    case ":$path_line:" in *":$dir:"*) ;; *) path_line="${path_line:+$path_line:}$dir" ;; esac
done

if [ "${CLAUDE_CODE_REMOTE:-}" = "true" ]; then
    # Claude Code cloud sessions set no CLAUDE_ENV_FILE and read no profile, and the image's own Node comes before
    # /usr/local/bin on their PATH. ~/.local/bin comes before it, so the tools are linked there, every time, so that a
    # snapshot from an older setup ends up the same as a fresh one. docs/cloud-sessions.md has the measurements
    bin_dir="$HOME/.local/bin"
    mkdir -p "$bin_dir"
    link_dirs=()
    sdk_ok "$dotnet_home/dotnet" && link_dirs+=("$dotnet_home")
    for dir in "${path_dirs[@]}"; do
        [ "$dir" != "$bin_dir" ] && [ "$dir" != "$dotnet_home" ] && link_dirs+=("$dir")
    done
    for dir in "${link_dirs[@]}"; do
        for tool in dotnet node npm npx flutter dart; do
            if [ -x "$dir/$tool" ]; then ln -sfn "$dir/$tool" "$bin_dir/$tool"; fi
        done
    done
    # With no DOTNET_ROOT, an apphost (the API, Aspire's resources) looks for .NET in /etc/dotnet/install_location
    if sdk_ok "$dotnet_home/dotnet" && [ -w /etc ]; then
        mkdir -p /etc/dotnet
        [ "$(cat /etc/dotnet/install_location 2>/dev/null)" = "$dotnet_home" ] ||
            echo "$dotnet_home" >/etc/dotnet/install_location
    fi
    log "Claude Code cloud: the tools are linked into $bin_dir"
elif [ -z "$path_line" ]; then
    log "Every tool is already on the PATH"
elif [ -n "${GITHUB_PATH:-}" ]; then
    # SetupDevEnvironment has already added its tools; actions/setup-dotnet provides .NET
    log "GitHub Actions: tools are on \$GITHUB_PATH"
elif [ -n "${CLAUDE_ENV_FILE:-}" ]; then
    log "Claude Code: adding the tools to \$CLAUDE_ENV_FILE"
    line="export PATH=\"$path_line:\$PATH\""
    grep -qxF "$line" "$CLAUDE_ENV_FILE" 2>/dev/null || echo "$line" >>"$CLAUDE_ENV_FILE"
    if [ -n "$dotnet_dir" ]; then
        grep -qxF "export DOTNET_ROOT=\"$dotnet_dir\"" "$CLAUDE_ENV_FILE" 2>/dev/null ||
            echo "export DOTNET_ROOT=\"$dotnet_dir\"" >>"$CLAUDE_ENV_FILE"
    fi
else
    log "Add the tools to your PATH, in your shell profile or this shell:"
    echo "  export PATH=\"$path_line:\$PATH\""
    [ -n "$dotnet_dir" ] && echo "  export DOTNET_ROOT=\"$dotnet_dir\""
fi

log "Bootstrap complete"
