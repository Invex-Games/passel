#!/usr/bin/env bash
# Tests of the backup (deploy/server/passel-backup), with Docker, against a throwaway PostgreSQL 18 and a local restic
# repository instead of Azure; a fake curl records the Healthchecks.io pings (docs/backups.md):
#
#   bash deploy/test/backup-tests.sh
#
#   1. Settings: backup.env's parsing, with a SAS token's & % = and leading ?, and what it refuses. Errors: which ones
#      say that a file is gone.
#   2. A PostgreSQL container labelled as the compose project passel-backuptest's, with roles.sql's roles, a passel
#      schema owned by passel_owner, rows, and a files volume owned by the API's user with mode 700.
#   3. init, run: one snapshot; the start and success pings.
#   4. restore-scratch: the restored database's counts, owners and files match what the backup recorded, after the
#      live data has changed.
#   5. A run while PostgreSQL is down fails and pings /fail; the next run succeeds, and the retention leaves one
#      snapshot for the day.
#   6. Files that change during a run: one deleted while the checksums are taken, one between them and restic, and one
#      while restic has it open, all in a run that succeeds; an unfinished upload, which is left out; and an unreadable
#      file and a wrong password, which fail the run. Each snapshot is restored, and one that holds tmp/, as earlier
#      backups did. A fake docker makes each happen at its moment.
#   7. With the local stack running (bash deploy/test/local-stack.sh), restore-production on its project
#      passel-gatetest: back up, with a file deleted meanwhile, change the data and the files, restore, and check they
#      are back, the API is healthy, and passel_api can read the restored tables.
#
# It removes what it started at the end, but not the local stack. The TestDeploy target runs it, locally and in CI,
# where the local stack isn't running, so step 7 is skipped.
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

    # As restic 0.20.0 and its image's busybox print them
    sorts_as() {
        local want=$1 line=$2 path=${3:-} others got=other
        : >"$ROOT/gone"
        others=$(sort_errors "$ROOT/gone" <<<"$line")
        [[ -z $others && $(<"$ROOT/gone") == "$path" ]] && got=gone
        [[ $got == other && $others != "$line" ]] && got=neither
        [[ $got == "$want" ]] && echo ok || echo "not ok: this error reads as $got, not $want: $line"
    }
    sorts_as gone "sha256sum: can't open './0a1b': No such file or directory" 0a1b
    sorts_as gone "find: ./0a1b: No such file or directory" 0a1b
    sorts_as gone "error: open /passel/files/0a1b: no such file or directory" 0a1b
    sorts_as gone "error: incomplete metadata for /passel/files/0a1b: xattr.list /passel/files/0a1b: no such file or directory" 0a1b
    sorts_as other "sha256sum: can't open './0a1b': Permission denied"
    sorts_as other "sha256sum: can't read './0a1b': I/O error"
    sorts_as other "error: open /passel/files/0a1b: permission denied"
    sorts_as other "error: open /passel/files/0a1b: input/output error"
    sorts_as other "error: failed to save /passel/files/0a1b: read /passel/files/0a1b: input/output error"
    sorts_as other "error: open /passel/db/passel.dump: no such file or directory"
    sorts_as other "error: incomplete metadata for /passel/files/0a1b: xattr.list /passel/files/0c2d: no such file or directory"
    rm -f "$ROOT/gone"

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

# --- 6. Files that change during a run -------------------------------------------------------------------------------

# A docker that makes something happen to a file of the volume $RACE_VOLUME at the right moment of a run, and passes
# every other call on as it is:
#
#   RACE_LISTING=<file>     deletes it when find has found it and sha256sum hasn't opened it yet
#   RACE_BEFORE=<file>      deletes it after the listing, before restic starts
#   RACE_READING=<file>     deletes it when restic has opened it but not looked at it further. restic reads one file at a
#                           time here, so while it reads a large file that sorts just before it, this one waits, opened
#   RACE_UNREADABLE=<file>  puts a file over it that not even root in a container may read, for the listing and restic
#   RACE_SKIPPED=<file>     has restic leave it out and say nothing, as it does with a deleted file, but it is still there
mkdir -p "$work/race"
cat >"$work/race/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
args=("$@")
image=0
while [[ $image -lt $# && ${args[image]} != restic/restic:* ]]; do image=$((image + 1)); done
options=("${args[@]:0:image}")
command=("${args[@]:image}")
case "${command[*]:1}" in
    backup\ *) step=restic ;;
    *sha256sum*/passel/db/files.sha256*) step=listing ;;
    *) exec "$REAL_DOCKER" "$@" ;;
esac

if [[ -n ${RACE_UNREADABLE:-} ]]; then
    options+=(--volume "/sys/bus/pci/rescan:/passel/files/$RACE_UNREADABLE:ro")
fi
if [[ $step == listing && -n ${RACE_LISTING:-} ]]; then
    options+=(--volume "$RACE_VOLUME:/race" --volume "$RACE_SHA256SUM:/usr/local/bin/sha256sum:ro" --env RACE_LISTING)
fi
if [[ $step == restic && -n ${RACE_SKIPPED:-} ]]; then
    command+=(--exclude "/passel/files/$RACE_SKIPPED")
fi
if [[ $step == restic && -n ${RACE_BEFORE:-} ]]; then
    "$REAL_DOCKER" run --rm --volume "$RACE_VOLUME:/race" --entrypoint rm "${command[0]}" "/race/$RACE_BEFORE"
fi
if [[ $step == restic && -n ${RACE_READING:-} ]]; then
    options+=(--volume "$RACE_VOLUME:/race" --env RACE_READING --env RESTIC_READ_CONCURRENCY=1 --entrypoint sh)
    command=("${command[0]}" -c '
        restic "$@" &
        until ls -l /proc/$!/fd 2>/dev/null | grep -q "/passel/files/$RACE_READING\$"; do
            grep -q "^State:.Z" /proc/$!/status && break
        done
        kill -STOP $!
        rm "/race/$RACE_READING"
        kill -CONT $!
        wait $!' restic "${command[@]:1}")
fi
exec "$REAL_DOCKER" "${options[@]}" "${command[@]}"
EOF
cat >"$work/race/sha256sum" <<'EOF'
#!/bin/sh
rm -f "/race/$RACE_LISTING"
exec /usr/bin/sha256sum "$@"
EOF
chmod 755 "$work/race/docker" "$work/race/sha256sum"
real_docker=$(command -v docker)

mkdir -p "$work/repo-race"
# racing [RACE_...=<file>...] <command...>
racing() {
    local races=()
    while [[ $1 == RACE_* ]]; do
        races+=("$1")
        shift
    done
    env "${races[@]}" RACE_VOLUME="$volume" RACE_SHA256SUM="$(host_path "$work/race/sha256sum")" \
        REAL_DOCKER="$real_docker" PATH="$work/race:$work/bin:$PATH" PASSEL_BACKUP_TEST_ROOT="$root" \
        PASSEL_BACKUP_TEST_PROJECT="$project" PASSEL_BACKUP_TEST_REPO_DIR="$work/repo-race" \
        bash "$script" "$@" >"$work/out" 2>&1
}
racing_restic() {
    docker run --rm --hostname passel --volume "$(host_path "$work/repo-race"):/repo" --env RESTIC_REPOSITORY=/repo \
        --env RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$root/backup.env")" "$@"
}

# As the API keeps them: files at the root, and an upload still arriving in tmp/. a-large is what restic is reading
# while b-reading waits
docker run --rm --volume "$volume:/files" --entrypoint sh "$restic_image" -c '
    cd /files && rm -rf u1/a/file2 && mkdir tmp && printf "half an upl" >tmp/arriving && truncate -s 128M a-large &&
    for file in b-reading c-listing d-before e-unreadable f-before g-skipped; do echo "$file" >"$file"; done &&
    chown -R 1654:1654 . && chmod -R go-rwx .'

expect_exit 0 "races: init" racing init
: >"$FAKE_CURL_LOG"
expect_exit 0 "races: a run in which three files are deleted" \
    racing RACE_LISTING=c-listing RACE_BEFORE=d-before RACE_READING=b-reading run
cp "$work/out" "$work/races.out"
grep -qF "sha256sum: can't open './c-listing': No such file or directory" "$work/races.out" &&
    ok || not_ok "races: a file vanished while the checksums were taken"
grep -qF "error: incomplete metadata for /passel/files/b-reading: xattr.list" "$work/races.out" &&
    ok || not_ok "races: a file vanished while restic had it open"
grep -q "checking the repository" "$work/races.out" && ok || not_ok "races: the run goes on to the retention and the check"
[[ $(sed -n 2p "$FAKE_CURL_LOG") == "$ping_url" && $(wc -l <"$FAKE_CURL_LOG") -eq 2 ]] &&
    ok || not_ok "races: the run pings success"
grep -q "files deleted while it ran: 3" "$FAKE_CURL_LOG.body" && ok || not_ok "races: the success ping counts the 3 files"

racing_restic "$restic_image" ls latest >"$work/ls.out" 2>&1
grep -qxF /passel/files/b-reading "$work/ls.out" && ok || not_ok "races: the snapshot holds the file restic had open"
! grep -qxF /passel/files/d-before "$work/ls.out" && ok || not_ok "races: the snapshot can't hold a file deleted before it"
! grep -q /passel/files/tmp "$work/ls.out" && ok || not_ok "races: the snapshot leaves tmp/ out"
racing_restic "$restic_image" dump latest /passel/db/files.sha256 >"$work/files.sha256" 2>/dev/null
grep -q ' \./d-before$' "$work/files.sha256" && ok || not_ok "races: the list holds the file deleted after it"
! grep -q ' \./tmp/' "$work/files.sha256" && ok || not_ok "races: the list leaves tmp/ out"

# The deleted file is explained, and the restore is as good as any
expect_exit 0 "races: restore-scratch" racing restore-scratch
grep -q "all 8 files in the snapshot match" "$work/out" && ok || not_ok "races: restore-scratch compares the 8 files"
grep -q "deleted while the backup ran, so listed but not in the snapshot: 1" "$work/out" &&
    grep -qE "missing +d-before" "$work/out" && ok || not_ok "races: restore-scratch names the deleted file, and says why"
grep -q "the scratch restore matches the backup" "$work/out" && ok || not_ok "races: restore-scratch says it matches"

# An earlier passel-backup's snapshot: with tmp/, where one listed upload has grown since and another has finished
racing_restic --entrypoint sh "$restic_image" -c '
    restic restore latest --target /t --quiet && mv /t/passel /passel && cd /passel &&
    rm files/a-large && sed -i "/ .\/a-large$/d; / .\/d-before$/d" db/files.sha256 &&
    mkdir -p files/tmp && echo "all of an upload" >files/tmp/arriving &&
    for upload in arriving finished; do
        echo "$(printf "half an upl" | sha256sum | cut -c 1-64)  ./tmp/$upload" >>db/files.sha256
    done && restic backup --quiet --host passel --tag older /passel' >/dev/null
older=$(racing_restic "$restic_image" snapshots --tag older --json | grep -oE '"short_id":"[0-9a-f]{8}"' | cut -d'"' -f4)
racing_restic "$restic_image" ls "$older" >"$work/ls.out" 2>&1
grep -qxF /passel/files/tmp/arriving "$work/ls.out" &&
    ok || not_ok "races: an older snapshot, with tmp/, was made"
expect_exit 0 "races: restore-scratch of an older snapshot, with tmp/" racing restore-scratch "$older"
grep -q "all 7 files match" "$work/out" && ok || not_ok "races: restore-scratch doesn't compare tmp/"

# A file that is there but can't be read, or that restic left out, fails the run, also when another was deleted. The
# snapshot is saved, and its restore passes none of them off as deleted
: >"$FAKE_CURL_LOG"
expect_exit 1 "races: a run with an unreadable file and one left out" \
    racing RACE_UNREADABLE=e-unreadable RACE_BEFORE=f-before RACE_SKIPPED=g-skipped run
[[ $(sed -n 2p "$FAKE_CURL_LOG") == "$ping_url/fail" ]] && ok || not_ok "races: an unreadable file pings /fail"
grep -qE "^error: .*/passel/files/e-unreadable: " "$work/out" && ok || not_ok "races: restic couldn't read the file"
grep -q "errors that files deleted during the backup don't explain" "$FAKE_CURL_LOG.body" &&
    ok || not_ok "races: the failure ping says why"
grep -q "still there, but not backed up: g-skipped" "$work/out" &&
    ok || not_ok "races: a file that restic left out, and is still there, isn't taken for a deleted one"
! grep -qE "still there.*f-before" "$work/out" && ok || not_ok "races: the deleted file isn't among the errors"
! grep -q "applying the retention" "$work/out" && ok || not_ok "races: a failed run forgets no snapshots"
expect_exit 1 "races: restore-scratch of the failed run's snapshot" racing restore-scratch
grep -q "missing: 2. The backup recorded 0 as deleted" "$work/out" &&
    ok || not_ok "races: restore-scratch says 2 files are missing, and not recorded as deleted"
[[ $(grep -A 1 "the backup couldn't read these files" "$work/out") == *e-unreadable* ]] &&
    ok || not_ok "races: restore-scratch says which file the backup couldn't read"

sed -i 's/^RESTIC_PASSWORD=.*/RESTIC_PASSWORD=wrong/' "$root/backup.env"
: >"$FAKE_CURL_LOG"
expect_exit 1 "races: a run with a wrong password" racing run
[[ $(sed -n 2p "$FAKE_CURL_LOG") == "$ping_url/fail" ]] && ok || not_ok "races: a wrong password pings /fail"
grep -q "wrong password" "$FAKE_CURL_LOG.body" && ok || not_ok "races: the failure ping says the password is wrong"
cp "$work/backup.env.saved" "$root/backup.env"

# --- 7. restore-production, on the local stack ------------------------------------------------------------------------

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
        rm -rf /files/backup-test && mkdir -p /files/backup-test /files/tmp && printf half >/files/tmp/backup-test &&
        head -c 100000 /dev/urandom >/files/backup-test/one && printf two >/files/backup-test/two &&
        printf gone >/files/backup-test/gone &&
        chown -R 1654:1654 /files/backup-test /files/tmp && chmod -R go-rwx /files/backup-test /files/tmp'
    stack_sums() {
        docker run --rm --volume "$stack_volume:/files:ro" --entrypoint sh "$restic_image" \
            -c 'cd /files && find . -type f -exec sha256sum {} + | sort -k 2'
    }
    # The file deleted between the listing and restic, and the unfinished upload, don't come back
    before=$(stack_sums | grep -vE ' \./(backup-test/gone|tmp/.*)$')

    expect_exit 0 "stack: init" stack_backup init
    stack_racing_run() (
        export RACE_BEFORE=backup-test/gone RACE_VOLUME=$stack_volume REAL_DOCKER=$real_docker PATH=$work/race:$PATH
        stack_backup run
    )
    expect_exit 0 "stack: run, with a file deleted meanwhile" stack_racing_run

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
        mv /t/passel /passel && restic backup --quiet --host passel --tag tampered,files-deleted=1 /passel' >/dev/null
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
    ! grep -q "warning: accepted differences" "$work/out" && ok || not_ok "stack: the restore matches the backup"
    grep -q "deleted while the backup ran, so listed but not in the snapshot: 1" "$work/out" &&
        ok || not_ok "stack: the restore says one file was deleted during the backup"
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
