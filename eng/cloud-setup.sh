#!/usr/bin/env bash
# Sets up a Claude Code cloud session on Passel. docs/cloud-sessions.md explains it, with the measurements behind it.
#
#   bash eng/cloud-setup.sh                   The environment's setup script: runs as root before the session, and
#                                             is snapshotted when it finishes in about 5 minutes. Runs the bootstrap,
#                                             restores the NuGet packages, and pulls the test images into Docker
#   bash eng/cloud-setup.sh --session-start   The SessionStart hook in .claude/settings.json: starts Docker, and runs
#                                             the bootstrap again so this branch's pins win over a stale snapshot
#   bash eng/cloud-setup.sh --pull-images     Starts Docker if needed and pulls the test images
#
# Every mode does nothing outside a Claude Code cloud environment, unless PASSEL_CLOUD_SETUP_FORCE=1. The setup script
# runs without the environment's variables, so this script sets the ones it needs itself.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

mode="${1:-setup}"
log_dir=/var/log/passel
session_log="$log_dir/session-start.log"
pull_log="$log_dir/pull-images.log"
docker_log="$log_dir/dockerd.log"

# Sessions set CLAUDE_CODE_REMOTE; the setup script runs without it, so it's read before this script sets it below
caller_remote="${CLAUDE_CODE_REMOTE:-}"

export PASSEL_TOOLS_DIR="${PASSEL_TOOLS_DIR:-/opt/passel-tools}"
export PASSEL_SETUP_MOBILE="${PASSEL_SETUP_MOBILE:-0}"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
# The bootstrap links the tools into ~/.local/bin when this is set; the setup script may run without it
export CLAUDE_CODE_REMOTE=true
export PATH="$HOME/.local/bin:$HOME/.dotnet:$PATH"

log() { printf '==> %s\n' "$*"; }

# Is this a Claude Code cloud machine? A session says so with CLAUDE_CODE_REMOTE. The setup script has no such variable:
# it runs as root in /home/user, with the repository cloned there
in_cloud() {
    [ "${PASSEL_CLOUD_SETUP_FORCE:-}" = "1" ] && return 0
    [ "$caller_remote" = "true" ] && return 0
    [ "$(id -u)" -eq 0 ] && [ "$root" = /home/user/passel ]
}

if ! in_cloud; then
    echo "eng/cloud-setup.sh: not a Claude Code cloud environment, so nothing to do" >&2
    exit 0
fi

mkdir -p "$log_dir"

# ---- Docker ------------------------------------------------------------------------------------------------------

docker_up() { docker info >/dev/null 2>&1; }

# Starts dockerd in the background, fully detached so that the hook doesn't wait for it, and waits for it to answer.
# `service docker start` fails in the cloud (its ulimit call isn't permitted); dockerd on its own starts in seconds
start_docker() {
    docker_up && return 0
    command -v dockerd >/dev/null 2>&1 || { echo "dockerd is not installed" >&2; return 1; }
    # A snapshot can hold the pid file and socket of a dockerd that is no longer running
    if [ -f /var/run/docker.pid ] && ! kill -0 "$(cat /var/run/docker.pid)" 2>/dev/null; then
        rm -f /var/run/docker.pid /var/run/docker.sock
    fi
    setsid nohup dockerd >>"$docker_log" 2>&1 </dev/null &
    for _ in $(seq 1 60); do
        docker_up && return 0
        sleep 0.5
    done
    echo "dockerd did not answer in 30 seconds: see $docker_log" >&2
    return 1
}

# Stops the dockerd that start_docker started, cleanly, so that the snapshot holds a consistent /var/lib/docker
stop_docker() {
    local pid
    pid="$(cat /var/run/docker.pid 2>/dev/null || true)"
    [ -n "$pid" ] || return 0
    kill -TERM "$pid" 2>/dev/null || return 0
    for _ in $(seq 1 60); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.5
    done
    # A dockerd still running would leave /var/lib/docker half written in the snapshot: fail, and keep its files
    if kill -0 "$pid" 2>/dev/null; then
        echo "dockerd ($pid) did not stop in 30 seconds: see $docker_log" >&2
        return 1
    fi
    rm -f /var/run/docker.pid /var/run/docker.sock
}

# The images the API's tests need: the PostgreSQL image ApiFixture names, and the Ryuk image of the Testcontainers
# version in Directory.Packages.props, read from its restored package (the DLL holds it as UTF-16)
test_images() {
    local postgres testcontainers dll ryuk=""
    postgres="$(grep -ho 'PostgreSqlBuilder("[^"]*")' tests/Passel.Api.Tests/Infrastructure/ApiFixture.cs |
        sed 's/.*("\(.*\)")/\1/' | head -n 1 || true)"
    echo "${postgres:-postgres:18}"
    testcontainers="$(sed -n 's/.*Include="Testcontainers[.A-Za-z]*" Version="\([^"]*\)".*/\1/p' \
        Directory.Packages.props | head -n 1)"
    if [ -n "$testcontainers" ]; then
        for dll in "$HOME/.nuget/packages/testcontainers/$testcontainers"/lib/*/Testcontainers.dll; do
            [ -f "$dll" ] || continue
            ryuk="$(tr -d '\0' <"$dll" | grep -ao 'testcontainers/ryuk:[0-9.]*@sha256:[0-9a-f]\{64\}' | head -n 1 || true)"
            [ -n "$ryuk" ] && break
        done
    fi
    if [ -n "$ryuk" ]; then echo "$ryuk"; else echo "testcontainers/ryuk:0.14.0"; fi
}

# Pulls each image that Docker doesn't have yet. Docker Hub sometimes answers 429, so each pull is retried with a
# backoff. All the pulls share one deadline, $1 seconds from now (120 by default), and each attempt is cut off at what
# is left of it, which keeps the setup script well inside its 5 minutes with time to stop Docker. A failed pull isn't
# fatal: Testcontainers pulls what is missing when the tests run
pull_images() {
    local image delay left ok=0 deadline=$((SECONDS + ${1:-120}))
    while IFS= read -r image; do
        [ -n "$image" ] || continue
        if docker image inspect "$image" >/dev/null 2>&1; then
            log "Docker already has $image"
            continue
        fi
        delay=5
        for attempt in 1 2 3 4 5; do
            left=$((deadline - SECONDS))
            if [ "$left" -le 0 ]; then
                echo "Out of time to pull $image" >&2
                ok=1
                break
            fi
            if timeout "$left" docker pull --quiet "$image" >/dev/null; then
                log "Pulled $image"
                break
            fi
            if [ "$attempt" -eq 5 ] || [ $((deadline - SECONDS)) -le "$delay" ]; then
                echo "Could not pull $image" >&2
                ok=1
                break
            fi
            echo "Pulling $image failed; trying again in $delay seconds" >&2
            sleep "$delay"
            delay=$((delay * 2))
        done
    done < <(test_images)
    return "$ok"
}

# ---- The modes ---------------------------------------------------------------------------------------------------

case "$mode" in
    setup)
        # The bootstrap is the slow part that the snapshot keeps: the .NET SDK, the .NET tools, Node and npm
        log "Running the bootstrap"
        bash eng/bootstrap.sh --headless || { log "The bootstrap failed; trying once more"; bash eng/bootstrap.sh --headless; }

        # Warms the NuGet cache for the first build, and puts the Testcontainers package where test_images reads it
        log "Restoring the NuGet packages"
        dotnet restore Passel.slnx --verbosity quiet || echo "The restore failed; the first build will restore" >&2

        log "Pulling the test images"
        # Whatever this script starts it stops again, even after a failed start: a dockerd that answered too late may
        # still be running. A failed stop fails the setup script, so that no snapshot keeps a half-written /var/lib/docker
        docker_was_up=0
        docker_up && docker_was_up=1
        if [ "$docker_was_up" -eq 0 ]; then start_docker || true; fi
        if docker_up; then
            pull_images || true
        else
            echo "Docker is not running, so no images were pulled" >&2
        fi
        if [ "$docker_was_up" -eq 0 ]; then stop_docker; fi
        log "Cloud setup complete"
        ;;

    --session-start)
        # A hook's output goes into the session's context, so this prints one line and keeps the detail in logs
        status=()
        if start_docker; then status+=("Docker running"); else status+=("Docker did not start (see $docker_log)"); fi

        # Idempotent and quick when nothing changed; installs what this branch's pins name when the snapshot is older
        if bash eng/bootstrap.sh --headless >"$session_log" 2>&1; then
            status+=("node $(node --version 2>/dev/null), npm $(npm --version 2>/dev/null), .NET SDK $(dotnet --version 2>/dev/null)")
        else
            status+=("the bootstrap failed (see $session_log)")
        fi

        # Pulls a missing test image in the background, so that the session doesn't wait for it
        if docker_up; then
            missing=0
            while IFS= read -r image; do
                docker image inspect "$image" >/dev/null 2>&1 || missing=1
            done < <(test_images)
            if [ "$missing" -eq 1 ]; then
                setsid nohup bash eng/cloud-setup.sh --pull-images >>"$pull_log" 2>&1 </dev/null &
                status+=("pulling the test images in the background (see $pull_log)")
            fi
        fi

        (IFS=';'; echo "Passel cloud session: ${status[*]}" | sed 's/;/; /g')
        ;;

    --pull-images)
        start_docker
        pull_images 600
        ;;

    *)
        echo "Usage: bash eng/cloud-setup.sh [--session-start | --pull-images]" >&2
        exit 2
        ;;
esac
