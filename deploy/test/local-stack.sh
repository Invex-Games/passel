#!/usr/bin/env bash
# Runs the production deploy on this machine, end to end, as the server runs it (docs/deploying.md):
#
#   bash deploy/test/local-stack.sh          build, deploy two releases, smoke test, roll back, smoke test again
#   bash deploy/test/local-stack.sh down     remove everything it started, volumes included
#
# It needs Docker and the .NET SDK, and uses ports 5000 (a local registry) and 8443 (a local Caddy) on 127.0.0.1.
#
#   1. PublishImages builds the two images twice, as versions 0.0.1-local.1 and 0.0.2-local.2, and pushes them to a
#      registry:2 container, so the deploy is by digest exactly as from ghcr.io.
#   2. A copy of /opt/passel in .tools/local-stack/root gets the files install.sh would install and a generated .env.
#   3. A Caddy container on the passel-edge network serves deploy/caddy/passel.link.caddy with its own local CA.
#   4. The deploy gate, in its test mode (PASSEL_GATE_TEST_ROOT), takes the same requests CI sends over SSH: deploy
#      the first release, deploy the second, roll back. After each, the SmokeTest target checks https://passel.link
#      through the local Caddy, with the version it expects.
#
# What it can't show: SSH, sudo and the forced command, Tailscale, Let's Encrypt and the owner's own Caddy.
set -euo pipefail

# Git Bash turns /paths in arguments into Windows paths; with that off, docker must be given native paths
export MSYS_NO_PATHCONV=1

host_path() {
    if command -v cygpath >/dev/null; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

repo=$(host_path "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)")
work=$repo/.tools/local-stack
root=$work/root
registry_port=5000
registry=localhost:$registry_port/invex-games
caddy_port=8443
registry_container=passel-local-registry
caddy_container=passel-local-caddy
network=passel-edge

gate() {
    echo "--- gate: $*"
    PASSEL_GATE_TEST_ROOT=$root PASSEL_GATE_TEST_REGISTRY=$registry \
        SSH_CONNECTION="127.0.0.1 0 127.0.0.1 22" SSH_ORIGINAL_COMMAND="$*" \
        bash "$repo/deploy/server/passel-deploy-gate"
}

smoke() {
    echo "--- smoke test, expecting $1"
    (cd "$repo" && dotnet atom SmokeTest --skip \
        --smoke-url https://passel.link \
        --smoke-version "$1" \
        --smoke-connect-to "127.0.0.1:$caddy_port" \
        --smoke-ca-cert "$(host_path "$work/caddy-root.crt")")
}

down() {
    if [[ -f $root/compose.yaml && -f $root/release.env ]]; then
        docker compose --project-name passel-gatetest --project-directory "$root" --file "$root/compose.yaml" \
            --env-file "$root/.env" --env-file "$root/release.env" down --volumes --remove-orphans || true
    fi
    docker rm --force "$caddy_container" "$registry_container" >/dev/null 2>&1 || true
    docker network rm "$network" >/dev/null 2>&1 || true
    rm -rf "$work"
    echo "Removed the local stack"
}

if [[ ${1:-} == down ]]; then
    down
    exit 0
fi

mkdir -p "$root"

# --- The registry --------------------------------------------------------------------------------------------------

if ! docker inspect "$registry_container" >/dev/null 2>&1; then
    docker run --detach --name "$registry_container" --publish "127.0.0.1:$registry_port:5000" registry:2 >/dev/null
fi

# --- Two releases ----------------------------------------------------------------------------------------------------

versions=(0.0.1-local.1 0.0.2-local.2)
declare -A api_digest web_digest

digest_of() {
    docker inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$registry/passel-$1:$2" |
        grep "^$registry/passel-$1@" | head -n 1 | cut -d@ -f2
}

for version in "${versions[@]}"; do
    (cd "$repo" && dotnet atom PublishImages --skip \
        --image-registry "$registry" --image-version "$version" --push-images true)
    api_digest[$version]=$(digest_of api "$version")
    web_digest[$version]=$(digest_of web "$version")
    echo "$version: api ${api_digest[$version]}, web ${web_digest[$version]}"
done

# For ssh-deploy.sh: the gate prunes the local tags, the digests stay
for version in "${versions[@]}"; do
    printf '%s %s %s\n' "$version" "${api_digest[$version]}" "${web_digest[$version]}"
done >"$work/releases.txt"

# --- What install.sh installs, and a .env ------------------------------------------------------------------------

cp "$repo/deploy/server/compose.yaml" "$repo/deploy/server/db-roles.sh" "$root/"
cp "$repo/src/Passel.Api/Database/roles.sql" "$root/"

if [[ ! -f $root/.env ]]; then
    {
        echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)"
        echo "PASSEL_OWNER_DB_PASSWORD=$(openssl rand -hex 32)"
        echo "PASSEL_API_DB_PASSWORD=$(openssl rand -hex 32)"
        echo "PASSEL_IDS_ALPHABET=$(printf '%s\n' {0..9} {A..Z} {a..z} | shuf | tr -d '\n')"
        echo "PASSEL_AUTH_SIGNING_KEY=$(openssl rand -base64 48)"
        echo "PASSEL_HOST=passel.link"
    } >"$root/.env"
fi

# A .env from before the signing key keeps its passwords and alphabet, and gains a key
if ! grep -q '^PASSEL_AUTH_SIGNING_KEY=' "$root/.env"; then
    echo "PASSEL_AUTH_SIGNING_KEY=$(openssl rand -base64 48)" >>"$root/.env"
fi

# --- The network and Caddy -----------------------------------------------------------------------------------------

docker network inspect "$network" >/dev/null 2>&1 || docker network create "$network" >/dev/null

printf '{\n\tlocal_certs\n\tskip_install_trust\n}\n\nimport /etc/caddy/passel.link.caddy\n' >"$work/Caddyfile"

if ! docker inspect "$caddy_container" >/dev/null 2>&1; then
    docker run --detach --name "$caddy_container" --network "$network" \
        --publish "127.0.0.1:$caddy_port:443" \
        --volume "$(host_path "$work/Caddyfile"):/etc/caddy/Caddyfile:ro" \
        --volume "$(host_path "$repo/deploy/caddy/passel.link.caddy"):/etc/caddy/passel.link.caddy:ro" \
        caddy:2-alpine >/dev/null
fi

# The local CA's root, which the smoke test trusts; Caddy creates it when it first issues a certificate
for _ in $(seq 1 30); do
    if docker cp "$caddy_container:/data/caddy/pki/authorities/local/root.crt" "$(host_path "$work/caddy-root.crt")" \
        >/dev/null 2>&1; then
        break
    fi
    sleep 1
done
[[ -f $work/caddy-root.crt ]] || { echo "Caddy made no local CA" >&2; exit 1; }

# --- Deploy, deploy, roll back -------------------------------------------------------------------------------------

first=${versions[0]}
second=${versions[1]}

gate deploy "$first" "${api_digest[$first]}" "${web_digest[$first]}"
smoke "$first"

gate deploy "$second" "${api_digest[$second]}" "${web_digest[$second]}"
smoke "$second"

gate rollback
smoke "$first"

gate status

echo
echo "The local stack passed: two deploys and a rollback, each smoke tested."
echo "It is still running; remove it with: bash deploy/test/local-stack.sh down"
