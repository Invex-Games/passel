#!/usr/bin/env bash
# Runs the Deploy and Rollback targets end to end over SSH, as CI does, against a throwaway SSH server
# (deploy/test/ssh/Dockerfile) whose forced command is the real deploy gate, in its test mode with a fake docker. The
# smoke tests run against the local stack, so start that first and leave it running:
#
#   bash deploy/test/local-stack.sh && bash deploy/test/ssh-deploy.sh
#
# The local stack ends on 0.0.1-local.1, and the fake docker changes nothing, so a smoke test passes only when the gate
# says 0.0.1-local.1 is running. That gives every path:
#
#   1. Deploy 0.0.2-local.2 as the first release: its smoke test fails, and the rollback fails too (there is no
#      previous release), which the job reports.
#   2. Deploy 0.0.1-local.1: it passes.
#   3. Deploy 0.0.2-local.2: its smoke test fails, and the job rolls back to 0.0.1-local.1.
#   4. Roll back: to 0.0.2-local.2, which the smoke test finds isn't running.
#   5. Requests the gate refuses, sent with ssh by hand.
#
# bash deploy/test/ssh-deploy.sh down removes the SSH server.
set -euo pipefail

export MSYS_NO_PATHCONV=1

host_path() {
    if command -v cygpath >/dev/null; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

repo=$(host_path "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)")
work=$repo/.tools/ssh-deploy
stack=$repo/.tools/local-stack
container=passel-test-sshd
port=2222
registry=localhost:5000/invex-games

if [[ ${1:-} == down ]]; then
    docker rm --force "$container" >/dev/null 2>&1 || true
    rm -rf "$work"
    echo "Removed the SSH server"
    exit 0
fi

[[ -f $stack/caddy-root.crt && -f $stack/releases.txt ]] || { echo "Start the local stack first: bash deploy/test/local-stack.sh" >&2; exit 1; }

mkdir -p "$work"
[[ -f $work/id ]] || ssh-keygen -q -t ed25519 -N "" -C passel-test -f "$work/id"

docker build --quiet --file deploy/test/ssh/Dockerfile --tag passel-test-sshd "$repo" >/dev/null
docker rm --force "$container" >/dev/null 2>&1 || true
docker run --detach --name "$container" --publish "127.0.0.1:$port:22" passel-test-sshd >/dev/null

# The key's line, as on the server, but with the test mode's settings in front of the gate
forced="PATH=/usr/local/fakebin:/usr/bin:/bin PASSEL_GATE_TEST_ROOT=/home/passel-deploy/root"
forced+=" PASSEL_GATE_TEST_REGISTRY=$registry FAKE_DOCKER_LOG=/home/passel-deploy/docker.log"
forced+=" /usr/local/bin/passel-deploy-gate"
printf 'command="%s",restrict %s\n' "$forced" "$(cat "$work/id.pub")" >"$work/authorized_keys"
docker exec "$container" install -d -o passel-deploy -g passel-deploy -m 700 /home/passel-deploy/.ssh
docker cp "$work/authorized_keys" "$container:/home/passel-deploy/.ssh/authorized_keys"
docker exec "$container" sh -c 'chown passel-deploy:passel-deploy /home/passel-deploy/.ssh/authorized_keys &&
    chmod 600 /home/passel-deploy/.ssh/authorized_keys'

known_hosts="[127.0.0.1]:$port $(docker exec "$container" cut -d' ' -f1-2 /etc/ssh/ssh_host_ed25519_key.pub)"
printf '%s\n' "$known_hosts" >"$work/known_hosts"

passed=0
failed=0

# Runs a target and checks its exit and that its output says what it should
expect() {
    local want=$1 says=$2 name=$3
    shift 3
    local got=0
    # The key goes in the environment, as CI passes it: Atom takes a value that starts with dashes for an option
    (cd "$repo" && DEPLOY_SSH_KEY=$(cat "$work/id") dotnet atom "$@" --skip \
        --deploy-host 127.0.0.1 --deploy-port "$port" --deploy-user passel-deploy \
        --deploy-known-hosts "$known_hosts" \
        --smoke-url https://passel.link --smoke-connect-to 127.0.0.1:8443 --smoke-ca-cert "$stack/caddy-root.crt") \
        >"$work/out" 2>&1 || got=$?
    sed -i 's/\x1b\[[0-9;]*m//g' "$work/out"
    # Atom wraps long lines; joined, the message can be searched whole
    tr -s ' \n' ' ' <"$work/out" >"$work/flat"

    if [[ $want == pass && $got -ne 0 ]] || [[ $want == fail && $got -eq 0 ]]; then
        failed=$((failed + 1))
        echo "FAIL: $name: exit $got" >&2
        tail -n 30 "$work/out" >&2
    elif ! grep -qF -- "$says" "$work/flat"; then
        failed=$((failed + 1))
        echo "FAIL: $name: no \"$says\" in its output" >&2
        tail -n 30 "$work/out" >&2
    else
        passed=$((passed + 1))
        echo "ok: $name"
    fi
}

v1=0.0.1-local.1
v2=0.0.2-local.2
# The digests local-stack.sh published
release() {
    local version api web
    read -r version api web < <(grep "^$1 " "$stack/releases.txt")
    printf -- '--release-version %s --api-image-digest %s --web-image-digest %s' "$version" "$api" "$web"
}

# shellcheck disable=SC2046 # release prints separate arguments
expect fail "Rolling back failed too" "first deploy whose smoke test fails" Deploy $(release "$v2")
# shellcheck disable=SC2046
expect pass "Smoke test passed" "deploy" Deploy $(release "$v1")
# shellcheck disable=SC2046
expect fail "Rolled back to $v1, which passed the smoke test" "deploy whose smoke test fails" Deploy $(release "$v2")
expect fail "reports version $v1, not $v2" "rollback, smoke tested" Rollback

# Straight through ssh: requests the gate refuses
ssh_gate() {
    ssh -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$work/known_hosts" \
        -i "$work/id" -p "$port" "$@"
}

for request in "status; id" "status && id" 'status $(id)' "deploy latest x y" "sh"; do
    got=0
    ssh_gate passel-deploy@127.0.0.1 "$request" >/dev/null 2>&1 || got=$?
    if [[ $got -eq 2 ]]; then passed=$((passed + 1)); echo "ok: refused \"$request\""; else
        failed=$((failed + 1)); echo "FAIL: \"$request\" exited $got, not 2" >&2; fi
done

echo "ssh deploy tests: $passed passed, $failed failed"
[[ $failed -eq 0 ]]
