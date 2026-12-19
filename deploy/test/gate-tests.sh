#!/usr/bin/env bash
# Tests of the deploy gate (deploy/server/passel-deploy-gate) that need neither Docker nor sudo: its argument checks,
# and its deploy, rollback and status runs against a fake docker that only records what it was asked. The TestDeploy
# target runs it, locally and in CI:
#
#   bash deploy/test/gate-tests.sh
#
# deploy/test/local-stack.sh runs the gate against a real Docker instead.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
gate=$here/../server/passel-deploy-gate

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

passed=0
failed=0

ok() {
    passed=$((passed + 1))
}

not_ok() {
    failed=$((failed + 1))
    echo "FAIL: $*" >&2
}

digest_a=sha256:$(printf 'a%.0s' {1..64})
digest_b=sha256:$(printf 'b%.0s' {1..64})
digest_c=sha256:$(printf 'c%.0s' {1..64})

# --- The checks, with the script sourced ---------------------------------------------------------------------------

# shellcheck source=../server/passel-deploy-gate
(
    # Sourced in a subshell with the test variables unset, so it takes the production settings
    unset PASSEL_GATE_TEST_ROOT
    # shellcheck disable=SC1090
    source "$gate"
    set +e

    expect() {
        local want=$1 name=$2
        shift 2
        if "$@" 2>/dev/null; then got=accept; else got=refuse; fi
        if [[ $got == "$want" ]]; then echo ok; else echo "not ok: $name: wanted $want, got $got"; fi
    }

    for version in 0.1.0 1.2.3 10.20.30 0.1.0-rc.4 1.0.0-alpha.beta-2.3 1.0.0-rc.12; do
        expect accept "version $version" is_version "$version"
    done
    for version in "" 1 1.2 01.2.3 1.02.3 v1.2.3 1.2.3+abc 1.2.3- "1.2.3 " "1.2.3-rc..1" "1.2.3-rc;id" \
        '1.2.3-$(id)' "1.2.3-$(printf 'x%.0s' {1..70})"; do
        expect refuse "version '$version'" is_version "$version"
    done

    expect accept "digest" is_digest "$digest_a"
    for digest in "" "${digest_a^^}" "sha512:${digest_a#sha256:}" "${digest_a}0" "${digest_a%a}" "${digest_a%a}g" \
        "sha256:" "$digest_a "; do
        expect refuse "digest '$digest'" is_digest "$digest"
    done

    expect accept "deploy" check_request deploy 1.2.3 "$digest_a" "$digest_b"
    expect accept "rollback" check_request rollback
    expect accept "status" check_request status
    expect refuse "nothing" check_request
    expect refuse "unknown verb" check_request restart
    expect refuse "upper-case verb" check_request DEPLOY 1.2.3 "$digest_a" "$digest_b"
    expect refuse "deploy without digests" check_request deploy 1.2.3
    expect refuse "deploy with one digest" check_request deploy 1.2.3 "$digest_a"
    expect refuse "deploy with an extra word" check_request deploy 1.2.3 "$digest_a" "$digest_b" --force
    expect refuse "deploy with a bad version" check_request deploy latest "$digest_a" "$digest_b"
    expect refuse "deploy with a tag for a digest" check_request deploy 1.2.3 "$digest_a" latest
    expect accept "rollback from a version" check_request rollback 1.2.3
    expect refuse "rollback from a non-version" check_request rollback latest
    expect refuse "rollback with two versions" check_request rollback 1.2.3 1.2.4
    expect refuse "status with an argument" check_request status --all

    expect accept "a request" split_request "deploy 1.2.3 $digest_a $digest_b"
    for request in "deploy;id" "status && id" 'status $(id)' "status \`id\`" "status|id" "status > /tmp/x" \
        "status *" "status ?" "status 'x'" 'status "x"' "status\nid" $'status\nid' $'status\tid' "status  all" \
        " status" "status " "status /etc/passwd" "status ~" "status {a,b}" "status\\" \
        "$(printf 'status %.0s' {1..60})"; do
        expect refuse "request '$request'" split_request "$request"
    done
) >"$work/checks.out"

while read -r line; do
    if [[ $line == ok ]]; then ok; else not_ok "${line#not ok: }"; fi
done <"$work/checks.out"

# --- Runs through SSH, with a fake docker ------------------------------------------------------------------------

root=$work/root
bin=$work/bin
mkdir -p "$root" "$bin"
touch "$root/compose.yaml" "$root/.env"

# The fake docker records every call (fake-docker)
cp "$here/fake-docker" "$bin/docker"
chmod +x "$bin/docker"

export FAKE_DOCKER_LOG=$work/docker.log
export FAKE_DOCKER_IMAGES=$work/images.txt
registry=registry.test/invex-games

run_gate() {
    : >"$FAKE_DOCKER_LOG"
    local status=0
    env PATH="$bin:$PATH" PASSEL_GATE_TEST_ROOT="$root" PASSEL_GATE_TEST_REGISTRY="$registry" \
        SSH_CONNECTION="100.64.0.9 50000 100.64.0.1 22" SSH_ORIGINAL_COMMAND="$1" \
        bash "$gate" >"$work/out" 2>"$work/err" || status=$?
    cat "$FAKE_DOCKER_LOG" >>"$work/all-docker.log"
    return "$status"
}

expect_exit() {
    local want=$1 name=$2 got=0
    shift 2
    "$@" || got=$?
    if [[ $got == "$want" ]]; then ok; else not_ok "$name: exit $got, wanted $want ($(tail -n 1 "$work/err"))"; fi
}

expect_no_docker() {
    if [[ -s $FAKE_DOCKER_LOG ]]; then not_ok "$1: docker ran: $(head -n 1 "$FAKE_DOCKER_LOG")"; else ok; fi
}

release() {
    sed -n "s/^$2=//p" "$root/$1" 2>/dev/null
}

for request in "" "deploy" "deploy 1.2.3 $digest_a" "deploy;id" "status; rm -rf /" "rollback now" \
    "deploy 1.2.3 $digest_a ${digest_b}x" "deploy 1.2.3+meta $digest_a $digest_b"; do
    expect_exit 2 "refused request '$request'" run_gate "$request"
    expect_no_docker "refused request '$request'"
done

expect_exit 0 "status before any deploy" run_gate status
grep -q "No release has been deployed" "$work/out" && ok || not_ok "status before any deploy says so"

expect_exit 1 "rollback before any deploy" run_gate rollback
expect_no_docker "rollback before any deploy"

# A first deploy whose API or web app fails to start leaves no containers restarting, and no release
export FAKE_DOCKER_FAIL_ON="release.next.env up --detach --wait --wait-timeout 300 --no-deps api web"
expect_exit 1 "first deploy failing to start" run_gate "deploy 0.9.0 $digest_a $digest_b"
unset FAKE_DOCKER_FAIL_ON
[[ ! -f $root/release.env ]] && ok || not_ok "a failed first deploy records no release"
grep -qF -- "rm --stop --force api web" "$FAKE_DOCKER_LOG" && ok || not_ok "a failed first deploy removes its containers"

# The first deploy
expect_exit 0 "first deploy" run_gate "deploy 1.0.0 $digest_a $digest_b"
[[ $(release release.env PASSEL_API_IMAGE) == "$registry/passel-api@$digest_a" ]] && ok || not_ok "first deploy: API image"
[[ $(release release.env PASSEL_WEB_IMAGE) == "$registry/passel-web@$digest_b" ]] && ok || not_ok "first deploy: web image"
[[ ! -f $root/release.previous.env ]] && ok || not_ok "first deploy: no previous release"
grep -q "pull --quiet $registry/passel-api@$digest_a" "$FAKE_DOCKER_LOG" && ok || not_ok "first deploy pulls the API by digest"
grep -q "run --rm --no-deps -T db-migrate" "$FAKE_DOCKER_LOG" && ok || not_ok "first deploy runs db-migrate"
grep -q "run --rm --no-deps -T db-roles" "$FAKE_DOCKER_LOG" && ok || not_ok "first deploy runs db-roles"
grep -q -- "--project-name passel-gatetest" "$FAKE_DOCKER_LOG" && ok || not_ok "test mode uses its own project"
grep -q "running 1.0.0" "$work/out" && ok || not_ok "first deploy says what runs"

# db-migrate must come before the API starts
migrate_line=$(grep -n "db-migrate" "$FAKE_DOCKER_LOG" | head -n 1 | cut -d: -f1)
api_line=$(grep -n "up --detach --wait .* api web" "$FAKE_DOCKER_LOG" | head -n 1 | cut -d: -f1)
[[ -n $migrate_line && -n $api_line && $migrate_line -lt $api_line ]] && ok || not_ok "db-migrate runs before the API starts"

# A second deploy keeps the first as the previous release
expect_exit 0 "second deploy" run_gate "deploy 1.1.0-rc.2 $digest_c $digest_b"
[[ $(release release.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "second deploy: current version"
[[ $(release release.previous.env PASSEL_VERSION) == 1.0.0 ]] && ok || not_ok "second deploy: previous version"

# Redeploying the running release keeps the previous one
expect_exit 0 "redeploy" run_gate "deploy 1.1.0-rc.2 $digest_c $digest_b"
[[ $(release release.previous.env PASSEL_VERSION) == 1.0.0 ]] && ok || not_ok "redeploy keeps the previous release"

# A failed deploy changes no release and puts the running one back
export FAKE_DOCKER_FAIL_ON=db-migrate
expect_exit 1 "deploy failing at db-migrate" run_gate "deploy 2.0.0 $digest_a $digest_a"
unset FAKE_DOCKER_FAIL_ON
[[ $(release release.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "failed deploy keeps the current release"
[[ $(release release.previous.env PASSEL_VERSION) == 1.0.0 ]] && ok || not_ok "failed deploy keeps the previous release"
[[ ! -f $root/release.next.env ]] && ok || not_ok "failed deploy leaves no release.next.env"
grep -q "failed at db-migrate" "$work/err" && ok || not_ok "failed deploy says where"
# db-roles has applied any password change in .env by then, so the running release is recreated to pick it up
grep -qF -- "--env-file $root/release.env up --detach --wait" "$FAKE_DOCKER_LOG" &&
    ok || not_ok "a deploy failing at db-migrate puts the running release back"

# Before db-roles has succeeded, the running release is left as it is: recreating it could only do harm, after a
# password change in .env that db-roles never applied, say
export FAKE_DOCKER_FAIL_ON=db-roles
expect_exit 1 "deploy failing at db-roles" run_gate "deploy 2.0.0 $digest_a $digest_a"
unset FAKE_DOCKER_FAIL_ON
[[ $(release release.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "a deploy failing at db-roles keeps the current release"
grep -q "failed at db-roles" "$work/err" && ok || not_ok "a deploy failing at db-roles says where"
! grep -qF -- "--env-file $root/release.env up" "$FAKE_DOCKER_LOG" &&
    ok || not_ok "a deploy failing at db-roles leaves the running release alone"

# A deploy whose API or web app fails to start puts the running release back
export FAKE_DOCKER_FAIL_ON="release.next.env up --detach --wait --wait-timeout 300 --no-deps api web"
expect_exit 1 "deploy failing to start" run_gate "deploy 2.0.0 $digest_a $digest_a"
unset FAKE_DOCKER_FAIL_ON
[[ $(release release.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "a deploy failing to start keeps the current release"
grep -qF -- "--env-file $root/release.env up --detach --wait" "$FAKE_DOCKER_LOG" &&
    ok || not_ok "a deploy failing to start puts the running release back"

# A rollback swaps the releases, and runs no db-migrate
expect_exit 0 "rollback" run_gate rollback
[[ $(release release.env PASSEL_VERSION) == 1.0.0 ]] && ok || not_ok "rollback: current version"
[[ $(release release.previous.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "rollback: previous version"
! grep -q db-migrate "$FAKE_DOCKER_LOG" && ok || not_ok "rollback runs no db-migrate"
grep -q "running 1.0.0" "$work/out" && ok || not_ok "rollback says what runs"

# A second rollback goes forward again
expect_exit 0 "second rollback" run_gate rollback
[[ $(release release.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "second rollback returns to the newer release"

# A rollback from a version that isn't the current one changes nothing: a deploy's automatic rollback must not undo
# a rollback that ran during its smoke test
expect_exit 3 "rollback from a version no longer running" run_gate "rollback 1.0.0"
expect_no_docker "rollback from a version no longer running"
[[ $(release release.env PASSEL_VERSION) == 1.1.0-rc.2 ]] && ok || not_ok "a refused rollback keeps the current release"
grep -q "not rolled back: 1.1.0-rc.2 is running, not 1.0.0" "$work/err" && ok || not_ok "a refused rollback says why"

# From the current version it rolls back as usual; a plain rollback then goes forward again
expect_exit 0 "rollback from the running version" run_gate "rollback 1.1.0-rc.2"
[[ $(release release.env PASSEL_VERSION) == 1.0.0 ]] && ok || not_ok "rollback from the running version: current"
expect_exit 0 "rollback forward again" run_gate rollback

# Status names both releases
expect_exit 0 "status" run_gate status
grep -q "Current:  1.1.0-rc.2" "$work/out" && grep -q "Previous: 1.0.0" "$work/out" && ok || not_ok "status names both releases"

# A release file with a tampered value is refused before docker sees it
sed -i "s|^PASSEL_API_IMAGE=.*|PASSEL_API_IMAGE=evil.example/passel-api@$digest_a|" "$root/release.previous.env"
expect_exit 1 "rollback to a tampered release" run_gate rollback
expect_no_docker "rollback to a tampered release"

# So is a release file with anything else in it, which Compose would read as a variable
printf 'COMPOSE_PROFILES=debug\n' >>"$root/release.env"
expect_exit 1 "status of a release with an extra variable" run_gate status
expect_no_docker "status of a release with an extra variable"

# Every call is logged
[[ $(grep -c "refused" "$root/deploy.log") -ge 8 ]] && ok || not_ok "refusals are logged"
grep -q "request from 100.64.0.9: deploy 1.0.0" "$root/deploy.log" && ok || not_ok "requests are logged with the client"

# The monitoring is its own compose project (docs/monitoring.md): every Compose call the gate made, in every run above,
# named its own project, and none could stop or remove another project's containers
compose_calls=$(grep '^compose ' "$work/all-docker.log" || true)
[[ -n $compose_calls ]] && ok || not_ok "the gate made Compose calls"
if grep -v -- '--project-name passel-gatetest ' <<<"$compose_calls" | grep -q .; then
    not_ok "a Compose call named another project: $(grep -v -- '--project-name passel-gatetest ' <<<"$compose_calls" | head -n 1)"
else
    ok
fi
if grep -qE -- ' down( |$)|--remove-orphans|monitoring' "$work/all-docker.log"; then
    not_ok "a docker call could touch the monitoring: $(grep -E -- ' down( |$)|--remove-orphans|monitoring' "$work/all-docker.log" | head -n 1)"
else
    ok
fi

# Outside test mode, as an ordinary user with no SSH request, it refuses and runs nothing
if [[ $EUID -ne 0 ]]; then
    : >"$FAKE_DOCKER_LOG"
    got=0
    env -u PASSEL_GATE_TEST_ROOT -u SSH_ORIGINAL_COMMAND PATH="$bin:$PATH" bash "$gate" status >/dev/null 2>&1 || got=$?
    [[ $got == 2 ]] && ok || not_ok "a direct run by an ordinary user is refused (exit $got)"
fi

echo "gate tests: $passed passed, $failed failed"
[[ $failed -eq 0 ]]
