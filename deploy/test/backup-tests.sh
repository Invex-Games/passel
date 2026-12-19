#!/usr/bin/env bash
# Tests of the backup (deploy/server/passel-backup), with Docker, against a throwaway PostgreSQL 18 and a local restic
# repository instead of Azure; a fake curl records the Healthchecks.io pings (docs/backups.md):
#
#   bash deploy/test/backup-tests.sh
#
#   1. Settings: backup.env's parsing, with a SAS token's & % = and leading ?, and what it refuses.
#   2. A PostgreSQL container labelled as the compose project passel-backuptest's, with roles.sql's roles, a passel
#      schema owned by passel_owner, rows, and a files volume owned by the API's user with mode 700.
#   3. init, run: one snapshot; the start and success pings.
#   4. restore-scratch: the restored database's counts, owners and files match what the backup recorded, after the
#      live data has changed.
#   5. A run while PostgreSQL is down fails and pings /fail; the next run succeeds, and the retention leaves one
#      snapshot for the day.
#   6. With the local stack running (bash deploy/test/local-stack.sh), restore-production on its project
#      passel-gatetest: back up, change the data and the files, restore, and check they are back, the API is healthy,
#      and passel_api can read the restored tables.
#
# It removes what it started at the end, but not the local stack. The TestDeploy target runs it, locally and in CI,
# where the local stack isn't running, so step 6 is skipped.
set -euo pipefail

export MSYS_NO_PATHCONV=1

host_path() {
    if command -v cygpath >/dev/null; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$here/../.." && pwd -P)
script=$repo/deploy/server/passel-backup
roles_sql=$repo/src/Passel.Api/Database/roles.sql
work=$repo/.tools/backup-test
project=passel-backuptest
postgres=$project-postgres
volume=${project}_files
restic_image=restic/restic:0.20.0@sha256:93999df80d4ac6cb148e82d2ef1fe6a81996f17ff535e772723538211b31555a
ping_url=https://hc-ping.test/0f3c2a7e-test

passed=0
failed=0

ok() {
    passed=$((passed + 1))
}

not_ok() {
    failed=$((failed + 1))
    echo "FAIL: $*" >&2
}

cleanup() {
    docker rm --force --volumes "$postgres" passel-restore-scratch >/dev/null 2>&1 || true
    docker volume rm "$volume" >/dev/null 2>&1 || true
    if [[ -n ${stack_root:-} ]]; then
        rm -f "$stack_root/backup.env"
        rm -rf "$stack_root/backup-state"
    fi
    # Files restic and PostgreSQL wrote as root in bind mounts: removed from a container
    if [[ -d $work ]]; then
        docker run --rm --volume "$(host_path "$work"):/work" --entrypoint sh "$restic_image" \
            -c 'rm -rf /work/* /work/.[!.]*' >/dev/null 2>&1 || true
        rm -rf "$work"
    fi
}
trap cleanup EXIT
cleanup

mkdir -p "$work/root" "$work/repo" "$work/bin"
root=$work/root

# The fake curl: records the URL each ping goes to, and its body
cat >"$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${@: -1}" >>"$FAKE_CURL_LOG"
cat >"$FAKE_CURL_LOG.body"
EOF
chmod +x "$work/bin/curl"
export FAKE_CURL_LOG=$work/curl.log

backup() {
    env PATH="$work/bin:$PATH" PASSEL_BACKUP_TEST_ROOT="$root" PASSEL_BACKUP_TEST_PROJECT="$project" \
        PASSEL_BACKUP_TEST_REPO_DIR="$work/repo" bash "$script" "$@" >"$work/out" 2>&1
}

expect_exit() {
    local want=$1 name=$2 got=0
    shift 2
    "$@" || got=$?
    if [[ $got == "$want" ]]; then ok; else not_ok "$name: exit $got, wanted $want"; tail -n 30 "$work/out" >&2; fi
}

psql_in() {
    local container=$1
    shift
    docker exec --interactive "$container" psql --no-psqlrc --quiet --tuples-only --no-align --username postgres \
        --set ON_ERROR_STOP=1 "$@"
}

snapshot_count() {
    backup snapshots && grep -cE '^[0-9a-f]{8} ' "$work/out" || true
}

# --- 1. Settings ---------------------------------------------------------------------------------------------------

sas='?sv=2022-11-02&si=restic&sr=c&sig=AbC%2Bd%2FeF%3D'
(
    export PASSEL_BACKUP_TEST_ROOT=$root
    # shellcheck source=../server/passel-backup
    source "$script"
    set +e

    printf 'RESTIC_PASSWORD=p@ss $word "quoted"\nAZURE_ACCOUNT_NAME=passelbackups\nAZURE_ACCOUNT_SAS=%s\r\n# a comment\n\nHEALTHCHECKS_PING_URL=%s/\n' \
        "$sas" "$ping_url" >"$CONFIG"
    if (read_config) 2>/dev/null; then
        read_config
        [[ $AZURE_ACCOUNT_SAS == "${sas#\?}" ]] && echo ok || echo "not ok: the SAS token reads as '$AZURE_ACCOUNT_SAS'"
        [[ $RESTIC_PASSWORD == 'p@ss $word "quoted"' ]] && echo ok || echo "not ok: the password reads as '$RESTIC_PASSWORD'"
        [[ $RESTIC_REPOSITORY == azure:restic:/ ]] && echo ok || echo "not ok: the default repository is '$RESTIC_REPOSITORY'"
        [[ $HEALTHCHECKS_PING_URL == "$ping_url" ]] && echo ok || echo "not ok: the ping URL reads as '$HEALTHCHECKS_PING_URL'"
    else
        echo "not ok: a good backup.env is refused"
    fi

    refuse() {
        printf '%b' "$2" >"$CONFIG"
        if (read_config) >/dev/null 2>&1; then echo "not ok: $1 is accepted"; else echo ok; fi
    }
    refuse "an unknown setting" 'RESTIC_PASSWORD=x\nAZURE_ACCOUNT_NAME=a\nAZURE_ACCOUNT_SAS=s\nPATH=/tmp\n'
    refuse "an empty password" 'AZURE_ACCOUNT_NAME=a\nAZURE_ACCOUNT_SAS=s\n'
    refuse "Azure without a SAS token" 'RESTIC_PASSWORD=x\nAZURE_ACCOUNT_NAME=a\n'
    refuse "a plain-http ping URL" 'RESTIC_PASSWORD=x\nAZURE_ACCOUNT_NAME=a\nAZURE_ACCOUNT_SAS=s\nHEALTHCHECKS_PING_URL=http://x\n'
    refuse "a line without =" 'RESTIC_PASSWORD=x\nexport\n'
    rm -f "$CONFIG"
    refuse "a missing backup.env" ''
    rm -f "$CONFIG"

    redacted=$(printf 'GET https://a.blob.core.windows.net/restic/x?si=restic&sig=AbC%%2Bd%%3D&sr=c: 403 "sig=xyz"\n' | redact)
    [[ $redacted == *"sig=REDACTED&sr=c"* && $redacted == *'"sig=REDACTED"'* && $redacted != *AbC* ]] &&
        echo ok || echo "not ok: a SAS signature in the log reads as: $redacted"

    for snapshot in latest 1a2b3c4d "$(printf 'a%.0s' {1..64})"; do
        (check_snapshot "$snapshot") 2>/dev/null && echo ok || echo "not ok: snapshot $snapshot is refused"
    done
    for snapshot in "" 1a2b3c ABCDEF12 "latest;id" "../x" "--host=x"; do
        (check_snapshot "$snapshot") 2>/dev/null && echo "not ok: snapshot '$snapshot' is accepted" || echo ok
    done
) >"$work/settings.out"

while read -r line; do
    if [[ $line == ok ]]; then ok; else not_ok "${line#not ok: }"; fi
done <"$work/settings.out"

expect_exit 1 "an unknown command" backup restore
expect_exit 1 "restore-production without a snapshot" backup restore-production --yes

# --- 2. A database and files -----------------------------------------------------------------------------------------

docker run --detach --name "$postgres" \
    --label "com.docker.compose.project=$project" --label com.docker.compose.service=postgres \
    --env POSTGRES_PASSWORD="$(openssl rand -hex 16)" --env POSTGRES_DB=passel postgres:18 >/dev/null
for _ in $(seq 1 120); do
    docker exec "$postgres" pg_isready --quiet --host 127.0.0.1 --username postgres && break
    sleep 1
done

psql_in "$postgres" --dbname passel <"$roles_sql"
psql_in "$postgres" --dbname passel <<'SQL'
set role passel_owner;
create schema passel;
create table passel.mt_doc_item (id bigint primary key, data jsonb not null);
create table passel.mt_doc_user (id text primary key, data jsonb not null);
create sequence passel.item_ids;
create function passel.item_count() returns bigint language sql as 'select count(*) from passel.mt_doc_item';
insert into passel.mt_doc_item select n, jsonb_build_object('note', 'note ' || n) from generate_series(1, 2500) n;
insert into passel.mt_doc_user select 'user' || n, '{}' from generate_series(1, 7) n;
grant usage on schema passel to passel_api;
grant select, insert, update, delete on all tables in schema passel to passel_api;
SQL

docker volume create "$volume" >/dev/null
docker run --rm --volume "$volume:/files" --entrypoint sh "$restic_image" -c '
    mkdir -p /files/u1/a /files/u2 &&
    for n in 1 2 3; do head -c $((n * 40000)) /dev/urandom >/files/u1/a/file$n; done &&
    printf "hello\n" >"/files/u2/a name with spaces.txt" &&
    chown -R 1654:1654 /files && chmod -R go-rwx /files && chmod 700 /files'

items_count() {
    psql_in "$1" --dbname passel --command "select count(*) from passel.mt_doc_item"
}

# --- 3. init and run -------------------------------------------------------------------------------------------------

printf 'RESTIC_REPOSITORY=/repo\nRESTIC_PASSWORD=%s\nHEALTHCHECKS_PING_URL=%s\n' "$(openssl rand -hex 32)" "$ping_url" \
    >"$root/backup.env"

expect_exit 0 "init" backup init
: >"$FAKE_CURL_LOG"
expect_exit 0 "the first run" backup run
[[ $(sed -n 1p "$FAKE_CURL_LOG") == "$ping_url/start" ]] && ok || not_ok "the run pings /start first"
[[ $(sed -n 2p "$FAKE_CURL_LOG") == "$ping_url" && $(wc -l <"$FAKE_CURL_LOG") -eq 2 ]] &&
    ok || not_ok "the run pings success, and nothing else"
grep -q "the backup succeeded" "$FAKE_CURL_LOG.body" && ok || not_ok "the success ping carries the log's end"
[[ ! -d $root/backup-state/stage ]] && ok || not_ok "the run removes its staged dump"
[[ $(snapshot_count) -eq 1 ]] && ok || not_ok "the run makes one snapshot"

# The snapshot holds the dump, the manifests and the files
docker run --rm --volume "$(host_path "$work/repo"):/repo" --env RESTIC_REPOSITORY=/repo \
    --env RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$root/backup.env")" "$restic_image" \
    ls latest >"$work/ls.out" 2>&1
for path in /passel/db/passel.dump /passel/db/tables.tsv /passel/db/files.sha256 /passel/db/backup.txt \
    /passel/files/u1/a/file3 "/passel/files/u2/a name with spaces.txt"; do
    grep -qxF "$path" "$work/ls.out" && ok || not_ok "the snapshot holds $path"
done

# --- 4. restore-scratch ------------------------------------------------------------------------------------------------

# The live data moves on; the scratch restore still matches what the backup recorded
psql_in "$postgres" --dbname passel --command "delete from passel.mt_doc_item where id > 2000"
docker run --rm --volume "$volume:/files" --entrypoint sh "$restic_image" -c 'rm /files/u1/a/file2'

volumes_before=$(docker volume ls --quiet | sort)
expect_exit 0 "restore-scratch" backup restore-scratch
[[ $(docker volume ls --quiet | sort) == "$volumes_before" ]] && ok || not_ok "restore-scratch leaves no volume behind"
grep -q "the scratch restore matches the backup" "$work/out" && ok || not_ok "restore-scratch says it matches"
grep -q "all 4 files match" "$work/out" && ok || not_ok "restore-scratch compares the 4 files"
grep -qE "passel\.mt_doc_item +2500 +2500" "$work/out" && ok || not_ok "restore-scratch restores 2500 items"
grep -q "belong to passel_owner" "$work/out" && ok || not_ok "restore-scratch checks the owners"
! docker inspect passel-restore-scratch >/dev/null 2>&1 && ok || not_ok "restore-scratch removes its PostgreSQL"
[[ ! -d $root/backup-state/restore ]] && ok || not_ok "restore-scratch removes the restored files"

expect_exit 1 "restore-scratch of a snapshot that does not exist" backup restore-scratch 0badc0de

# --- 5. A failed run, then the retention ---------------------------------------------------------------------------

docker stop "$postgres" >/dev/null
: >"$FAKE_CURL_LOG"
expect_exit 1 "a run with PostgreSQL down" backup run
[[ $(sed -n 1p "$FAKE_CURL_LOG") == "$ping_url/start" && $(sed -n 2p "$FAKE_CURL_LOG") == "$ping_url/fail" ]] &&
    ok || not_ok "a failed run pings /start, then /fail"
grep -q "postgres container is not running" "$FAKE_CURL_LOG.body" && ok || not_ok "the failure ping says why"

docker start "$postgres" >/dev/null
for _ in $(seq 1 60); do
    docker exec "$postgres" pg_isready --quiet --host 127.0.0.1 --username postgres && break
    sleep 1
done
# 120 nights of earlier snapshots, one a day, so the next run's retention has something to remove
docker run --rm --hostname passel --volume "$(host_path "$work/repo"):/repo" --env RESTIC_REPOSITORY=/repo \
    --env RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$root/backup.env")" --entrypoint sh "$restic_image" -c '
    mkdir -p /passel && echo old >/passel/old && now=$(date +%s) &&
    for day in $(seq 1 120); do
        restic backup --quiet --host passel --tag nightly /passel \
            --time "$(date -u -d "@$((now - day * 86400))" "+%Y-%m-%d 03:30:00")" || exit 1
    done'
[[ $(snapshot_count) -eq 121 ]] && ok || not_ok "120 earlier snapshots were made"

expect_exit 0 "the next run" backup run
cp "$work/out" "$work/run2.out"
grep -q "keep-daily 7 --keep-weekly 4 --keep-monthly 3" "$work/run2.out" && ok || not_ok "the run states the retention"
backup snapshots
kept=$(grep -cE '^[0-9a-f]{8} ' "$work/out" || true)
oldest=$(grep -oE '^[0-9a-f]{8} +[0-9]{4}-[0-9]{2}-[0-9]{2}' "$work/out" | awk '{ print $2 }' | sort | head -n 1)
age=$(((($(date -u +%s) - $(date -u -d "$oldest" +%s)) / 86400)))
# 7 daily, 4 weekly and 3 monthly snapshots overlap, so at most 14 remain; the oldest is a monthly one, never older
# than 90 days (decision 0010)
[[ $kept -ge 7 && $kept -le 14 ]] && ok || not_ok "the retention keeps 7 to 14 snapshots, not $kept"
[[ $age -le 90 ]] && ok || not_ok "the retention keeps nothing older than 90 days, but the oldest is $age days old"

# Without a ping URL, as in the restore drill, a run still succeeds, and says nothing will alert
cp "$root/backup.env" "$work/backup.env.saved"
sed -i '/^HEALTHCHECKS_PING_URL=/d' "$root/backup.env"
: >"$FAKE_CURL_LOG"
expect_exit 0 "a run without a ping URL" backup run
grep -q "HEALTHCHECKS_PING_URL is empty" "$work/out" && ok || not_ok "a run without a ping URL warns"
[[ ! -s $FAKE_CURL_LOG ]] && ok || not_ok "a run without a ping URL pings nothing"
cp "$work/backup.env.saved" "$root/backup.env"

# A history with a long gap: 8 snapshots a month apart, the newest 100 days old, which the policies alone would keep
# 3 of. The next run forgets everything older than 90 days
mkdir -p "$work/repo-sparse"
sparse() {
    env PATH="$work/bin:$PATH" PASSEL_BACKUP_TEST_ROOT="$root" PASSEL_BACKUP_TEST_PROJECT="$project" \
        PASSEL_BACKUP_TEST_REPO_DIR="$work/repo-sparse" bash "$script" "$@" >"$work/out" 2>&1
}
expect_exit 0 "sparse: init" sparse init
docker run --rm --hostname passel --volume "$(host_path "$work/repo-sparse"):/repo" --env RESTIC_REPOSITORY=/repo \
    --env RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$root/backup.env")" --entrypoint sh "$restic_image" -c '
    mkdir -p /passel && echo old >/passel/old && now=$(date +%s) &&
    for day in 100 130 160 190 220 250 280 310; do
        restic backup --quiet --host passel --tag nightly /passel \
            --time "$(date -u -d "@$((now - day * 86400))" "+%Y-%m-%d 03:30:00")" || exit 1
    done'
expect_exit 0 "sparse: a run after the gap" sparse run
sparse snapshots
kept=$(grep -cE '^[0-9a-f]{8} ' "$work/out" || true)
[[ $kept -eq 1 ]] && ok || not_ok "sparse: only the new snapshot remains, not $kept"

# Only one command runs at a time: a second waits for the first's lock. flock is Linux's: Git Bash has none
if command -v flock >/dev/null; then
    flock "$root/backup-state/.operation.lock" sleep 4 &
    sleep 1
    started=$(date +%s)
    expect_exit 0 "a run while another holds the lock" backup run
    grep -q "waiting for another passel-backup to finish" "$work/out" && ok || not_ok "a second command says it waits"
    [[ $(($(date +%s) - started)) -ge 3 ]] && ok || not_ok "a second command waits for the lock"
    wait
fi

# --- 6. restore-production, on the local stack ------------------------------------------------------------------------

stack_root=$repo/.tools/local-stack/root
stack_project=passel-gatetest
stack_postgres=$(docker ps --quiet --filter "label=com.docker.compose.project=$stack_project" \
    --filter label=com.docker.compose.service=postgres --filter status=running)

if [[ -z $stack_postgres || ! -f $stack_root/release.env ]]; then
    stack_root=
    echo "The local stack isn't running, so restore-production was not tested (bash deploy/test/local-stack.sh)"
else
    stack_backup() {
        env PATH="$work/bin:$PATH" PASSEL_BACKUP_TEST_ROOT="$stack_root" PASSEL_BACKUP_TEST_PROJECT="$stack_project" \
            PASSEL_BACKUP_TEST_REPO_DIR="$work/stack-repo" bash "$script" "$@" >"$work/out" 2>&1
    }
    stack_volume=${stack_project}_files
    mkdir -p "$work/stack-repo"
    cp "$root/backup.env" "$stack_root/backup.env"

    # A table of our own beside the API's, as passel_owner, which db-migrate's grants then cover
    psql_in "$stack_postgres" --dbname passel <<'SQL'
set role passel_owner;
drop table if exists passel.backup_test;
create table passel.backup_test (id int primary key);
insert into passel.backup_test select generate_series(1, 300);
SQL
    docker run --rm --volume "$stack_volume:/files" --entrypoint sh "$restic_image" -c '
        rm -rf /files/backup-test && mkdir -p /files/backup-test &&
        head -c 100000 /dev/urandom >/files/backup-test/one && printf two >/files/backup-test/two &&
        chown -R 1654:1654 /files/backup-test && chmod -R go-rwx /files/backup-test'
    stack_sums() {
        docker run --rm --volume "$stack_volume:/files:ro" --entrypoint sh "$restic_image" \
            -c 'cd /files && find . -type f -exec sha256sum {} + | sort -k 2'
    }
    before=$(stack_sums)

    expect_exit 0 "stack: init" stack_backup init
    expect_exit 0 "stack: run" stack_backup run

    # Everything changes after the backup
    psql_in "$stack_postgres" --dbname passel \
        --command "delete from passel.backup_test where id > 100" --command "insert into passel.backup_test values (1000)"
    docker run --rm --volume "$stack_volume:/files" --entrypoint sh "$restic_image" \
        -c 'rm /files/backup-test/one && printf new >/files/backup-test/new'

    expect_exit 1 "stack: restore-production without --yes or a terminal" stack_backup restore-production latest </dev/null
    good=$(docker run --rm --volume "$(host_path "$work/stack-repo"):/repo" --env RESTIC_REPOSITORY=/repo \
        --env RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$stack_root/backup.env")" "$restic_image" snapshots --tag nightly --json |
        grep -oE '"short_id":"[0-9a-f]{8}"' | tail -n 1 | cut -d'"' -f4)

    # A snapshot whose recorded counts don't match its dump: the restore stops before starting anything
    stack_password=$(sed -n 's/^RESTIC_PASSWORD=//p' "$stack_root/backup.env")
    docker run --rm --hostname passel --volume "$(host_path "$work/stack-repo"):/repo" --env RESTIC_REPOSITORY=/repo \
        --env RESTIC_PASSWORD="$stack_password" --entrypoint sh "$restic_image" -c '
        restic restore latest --target /t --quiet &&
        printf "passel.not_restored\t5\n" >>/t/passel/db/tables.tsv &&
        mv /t/passel /passel && restic backup --quiet --host passel --tag tampered /passel' >/dev/null
    tampered=$(docker run --rm --volume "$(host_path "$work/stack-repo"):/repo" --env RESTIC_REPOSITORY=/repo \
        --env RESTIC_PASSWORD="$stack_password" "$restic_image" snapshots --tag tampered --json |
        grep -oE '"short_id":"[0-9a-f]{8}"' | head -n 1 | cut -d'"' -f4)
    [[ -n $tampered ]] && ok || not_ok "stack: a tampered snapshot was made"
    expect_exit 1 "stack: restore-production of a snapshot that differs" \
        stack_backup restore-production --yes "$tampered"
    grep -q "not started" "$work/out" && ok || not_ok "stack: a restore that differs says it didn't start"
    [[ -z $(docker ps --quiet --filter "label=com.docker.compose.project=$stack_project" \
        --filter label=com.docker.compose.service=api) ]] && ok || not_ok "stack: a restore that differs leaves the API stopped"
    expect_exit 0 "stack: restore-production accepting the differences" \
        stack_backup restore-production --yes --accept-differences "$tampered"
    grep -q "accepted differences in 1 of 3 checks" "$work/out" && ok || not_ok "stack: accepted differences are reported"

    expect_exit 0 "stack: restore-production" stack_backup restore-production --yes "$good"
    grep -q "production now holds snapshot $good" "$work/out" && ok || not_ok "stack: restore-production says it is done"
    ! grep -q "warning: the restore differs" "$work/out" && ok || not_ok "stack: the restore matches the backup"
    grep -q "saved the database as it was" "$work/out" && ok || not_ok "stack: the database is saved before the restore"

    stack_postgres=$(docker ps --quiet --filter "label=com.docker.compose.project=$stack_project" \
        --filter label=com.docker.compose.service=postgres --filter status=running)
    [[ $(psql_in "$stack_postgres" --dbname passel --command "select count(*), max(id) from passel.backup_test") == "300|300" ]] &&
        ok || not_ok "stack: the rows are back as they were"
    [[ $(stack_sums) == "$before" ]] && ok || not_ok "stack: the files are back as they were"
    [[ $(psql_in "$stack_postgres" --dbname passel --command \
        "select has_table_privilege('passel_api', 'passel.backup_test', 'select,insert,update,delete')") == t ]] &&
        ok || not_ok "stack: passel_api can use the restored tables"
    [[ $(docker run --rm --volume "$stack_volume:/files:ro" --entrypoint sh "$restic_image" \
        -c 'stat -c "%u %a" /files') == "1654 700" ]] && ok || not_ok "stack: the files volume is the API's, mode 700"
    api_health=$(docker inspect --format '{{.State.Health.Status}}' "$(docker ps --quiet \
        --filter "label=com.docker.compose.project=$stack_project" --filter label=com.docker.compose.service=api)")
    [[ $api_health == healthy ]] && ok || not_ok "stack: the API is healthy after the restore ($api_health)"

    psql_in "$stack_postgres" --dbname passel --command "drop table passel.backup_test"
    docker run --rm --volume "$stack_volume:/files" --entrypoint sh "$restic_image" -c 'rm -rf /files/backup-test'
fi

echo "backup tests: $passed passed, $failed failed"
[[ $failed -eq 0 ]]
