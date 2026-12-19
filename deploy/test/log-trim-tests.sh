#!/usr/bin/env bash
# Tests of the log trim (deploy/server/passel-log-trim, docs/monitoring.md#log-retention). The TestDeploy target runs
# it, locally and in CI:
#
#   bash deploy/test/log-trim-tests.sh
#
#   1. With a fake docker and log files written here, at a fixed time: a file whose first line is more than 13 days
#      old is removed when it is rotated and emptied when it is the one Docker writes; a younger one, one at the
#      cutoff to the second, an empty one, one that isn't a json-file log and a container with another driver are
#      left alone; a "time" inside a line's own text is not the line's time; gzipped rotations are read; it looks at
#      the projects passel and passel-monitoring by default; a second run changes nothing; it fails when docker ps does.
#   2. On this machine's Docker, with a container that writes a line every 50 ms into small rotating files, and the
#      clock moved 30 days on: the trim empties the file Docker writes and removes the rotated ones, and then the
#      container keeps running, Docker keeps appending at the file's new start, rotates again, and "docker logs"
#      still reads it. The trim runs in a container that sees Docker's files, as root does on the server.
#
# It removes what it started at the end.
set -euo pipefail

export MSYS_NO_PATHCONV=1

host_path() {
    if command -v cygpath >/dev/null; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$here/../.." && pwd -P)
script=$repo/deploy/server/passel-log-trim

readonly PROJECT=passel-logtrimtest
readonly WRITER=$PROJECT-writer
readonly HELPER_IMAGE=$PROJECT-helper
readonly ALPINE_IMAGE=alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

work=$(mktemp -d)

passed=0
failed=0

ok() {
    passed=$((passed + 1))
    echo "ok: $*"
}

not_ok() {
    failed=$((failed + 1))
    echo "FAIL: $*" >&2
}

check() {
    local name=$1
    shift
    if "$@"; then ok "$name"; else not_ok "$name"; fi
}

cleanup() {
    docker rm --force "$WRITER" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

# --- 1. The rules, with a fake docker -------------------------------------------------------------------------------

logs=$work/containers
fake=$work/fake
mkdir -p "$logs" "$fake" "$work/bin"

# The fake docker: "ps" lists the ids in ps.<project>, "inspect" prints inspect.<id>, and every call is recorded
cat >"$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_DIR/calls"
case $1 in
    ps)
        [[ -n ${FAKE_PS_FAILS:-} ]] && exit 1
        for word in "$@"; do
            [[ $word == label=com.docker.compose.project=* ]] && project=${word#label=com.docker.compose.project=}
        done
        cat "$FAKE_DIR/ps.${project:-}" 2>/dev/null || true
        ;;
    inspect)
        cat "$FAKE_DIR/inspect.${*: -1}" 2>/dev/null || exit 1
        ;;
esac
EOF
chmod +x "$work/bin/docker"

# A json-file line, as Docker writes it, at a time to the second
line() {
    printf '{"log":"%s\\n","stream":"stdout","attrs":{"com.docker.compose.project":"passel"},"time":"%s.123456789Z"}\n' \
        "$1" "$2"
}

# A container: its project, id, service and driver, and its active log file's path
container() {
    local project=$1 id=$2 service=$3 driver=${4:-json-file}
    printf '%s\n' "$id" >>"$fake/ps.$project"
    printf '%s|%s|%s\n' "$driver" "$service" "$logs/$id/$id-json.log" >"$fake/inspect.$id"
    mkdir -p "$logs/$id"
}

file_of() {
    printf '%s/%s/%s-json.log%s' "$logs" "$1" "$1" "${2:-}"
}

# The time is 2026-12-20T00:00:00Z, so the cutoff is 2026-12-07T00:00:00
now=$(date -u -d 2026-12-20T00:00:00Z +%s)

container passel api1 api
line "started" 2026-12-01T00:00:00 >"$(file_of api1)"
line "later" 2026-12-19T00:00:00 >>"$(file_of api1)"
line "older" 2026-11-30T00:00:00 >"$(file_of api1 .1)"
line "oldest" 2026-11-29T00:00:00 >"$(file_of api1 .2)"

container passel pg1 postgres
line "young" 2026-12-15T00:00:00 >"$(file_of pg1)"
line "a second past" 2026-12-06T23:59:59 >"$(file_of pg1 .1)"
line "gzipped" 2026-12-01T00:00:00 | gzip >"$(file_of pg1 .2.gz)"

container passel web1 web
line "at the cutoff" 2026-12-07T00:00:00 >"$(file_of web1)"
line "a second inside" 2026-12-07T00:00:01 >"$(file_of web1 .1)"

container passel-monitoring loki1 loki
line 'quoted: {\"time\":\"2020-01-01T00:00:00Z\"}' 2026-12-18T00:00:00 >"$(file_of loki1)"
# The same line with its time before its attrs, which Docker doesn't write today
printf '{"log":"time first\\n","stream":"stdout","time":"2026-11-30T00:00:00.1Z","attrs":{}}\n' >"$(file_of loki1 .1)"

container passel mig1 db-migrate local
line "another driver" 2026-11-01T00:00:00 >"$(file_of mig1)"

container passel bad1 db-roles
printf 'not a json-file line\n' >"$(file_of bad1)"

container passel empty1 grafana
: >"$(file_of empty1)"

# Listed, then gone before its inspect
printf 'gone1\n' >>"$fake/ps.passel"

container other other1 app
line "another project" 2026-11-01T00:00:00 >"$(file_of other1)"

run_trim() {
    PATH=$work/bin:$PATH FAKE_DIR=$fake PASSEL_LOG_TRIM_NOW=$now bash "$script"
}

output=$(run_trim)
echo "$output" | sed 's/^/  /'

exists() { [[ -e $1 ]]; }
missing() { [[ ! -e $1 ]]; }
is_empty() { [[ -f $1 && ! -s $1 ]]; }
has_lines() { [[ -s $1 ]]; }
contains() { grep -qF -- "$2" <<<"$1"; }

check "emptied the active file whose first line is old" is_empty "$(file_of api1)"
check "removed an old rotated file" missing "$(file_of api1 .1)"
check "removed an older rotated file" missing "$(file_of api1 .2)"
check "kept a young active file" has_lines "$(file_of pg1)"
check "removed a rotated file a second past the cutoff" missing "$(file_of pg1 .1)"
check "removed an old gzipped rotated file" missing "$(file_of pg1 .2.gz)"
check "kept a file at the cutoff" has_lines "$(file_of web1)"
check "kept a rotated file a second inside the cutoff" has_lines "$(file_of web1 .1)"
check "took the line's time, not a time in its text" has_lines "$(file_of loki1)"
check "read a time that comes before the attrs" missing "$(file_of loki1 .1)"
check "left a container with another driver alone" has_lines "$(file_of mig1)"
check "left a file that isn't a json-file log alone" has_lines "$(file_of bad1)"
check "left an empty file alone" exists "$(file_of empty1)"
check "left a project it wasn't asked about alone" has_lines "$(file_of other1)"
check "reported the file that isn't a json-file log" \
    contains "$output" 'trim service=db-roles file=bad1-json.log error="not a json-file log"'
check "reported what it emptied" \
    contains "$output" "trim service=api file=api1-json.log action=emptied oldest=2026-12-01T00:00:00"
check "reported what it removed" \
    contains "$output" "trim service=postgres file=pg1-json.log.2.gz action=removed oldest=2026-12-01T00:00:00"
check "summed up: six json-file containers, five removed, one emptied" \
    contains "$output" "trim containers=6 removed=5 emptied=1"
check "looked at passel and passel-monitoring by default" bash -c \
    'grep -q "project=passel\$" "$1" && grep -q "project=passel-monitoring\$" "$1" && ! grep -q "project=other" "$1"' \
    _ "$fake/calls"

output=$(run_trim)
check "a second run changes nothing" contains "$output" "trim containers=6 removed=0 emptied=0"

status=0
output=$(FAKE_PS_FAILS=1 run_trim) || status=$?
check "fails when docker ps fails" test "$status" -eq 1
check "says why" contains "$output" 'trim error="docker ps failed for the project passel"'

# --- 2. On Docker -----------------------------------------------------------------------------------------------------

root=$(docker info --format '{{.DockerRootDir}}')

docker build --quiet --tag "$HELPER_IMAGE" - >/dev/null <<EOF
FROM $ALPINE_IMAGE
RUN apk add --no-cache bash docker-cli
EOF

# Runs a command in a container that sees Docker's files and its socket, as root on the server does
helper() {
    docker run --rm \
        --volume /var/run/docker.sock:/var/run/docker.sock \
        --volume "$root/containers:$root/containers" \
        --volume "$(host_path "$script"):/usr/local/bin/passel-log-trim:ro" \
        "$@"
}

docker run --detach --name "$WRITER" \
    --label "com.docker.compose.project=$PROJECT" --label com.docker.compose.service=writer \
    --log-driver json-file --log-opt max-size=2k --log-opt max-file=3 \
    --log-opt labels=com.docker.compose.project,com.docker.compose.service \
    "$ALPINE_IMAGE" sh -c 'i=0; while true; do i=$((i + 1)); echo "line $i"; sleep 0.05; done' >/dev/null
log_path=$(docker inspect --format '{{.LogPath}}' "$WRITER")

# Until both rotated files are there
rotated() {
    helper "$HELPER_IMAGE" sh -c "test -s '$log_path.1' && test -s '$log_path.2'"
}
for _ in $(seq 1 30); do
    rotated && break
    sleep 1
done
check "Docker rotated the writer's log twice" rotated

last_before=$(docker logs "$WRITER" 2>&1 | tail -n 1)
future=$(($(date -u +%s) + 30 * 86400))
output=$(helper --env "PASSEL_LOG_TRIM_PROJECTS=$PROJECT" --env "PASSEL_LOG_TRIM_NOW=$future" "$HELPER_IMAGE" \
    passel-log-trim)
echo "$output" | sed 's/^/  /'
check "emptied the writer's file and removed both rotated ones" \
    contains "$output" "trim containers=1 removed=2 emptied=1"

sleep 1
# Read whole: head would end docker logs early, and pipefail would end this script
first_after=$(docker logs "$WRITER" 2>&1 | sed -n 1p)
check "docker logs no longer has the lines from before" \
    test "${first_after#line }" -gt "${last_before#line }"
check "Docker appends at the emptied file's start" \
    helper "$HELPER_IMAGE" sh -c "head -c 1 '$log_path' | grep -q '{'"

sleep 5
check "Docker rotates again after the trim" \
    helper "$HELPER_IMAGE" sh -c "test -s '$log_path.1'"
check "the writer is still running" \
    test "$(docker inspect --format '{{.State.Running}}' "$WRITER")" = true
check "docker logs still reads it" bash -c 'docker logs "$1" >/dev/null 2>&1' _ "$WRITER"

echo
echo "$passed passed, $failed failed"
[[ $failed -eq 0 ]]
