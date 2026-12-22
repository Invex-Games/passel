# Backups and restore

Every night the server backs up Passel's database and files with **restic** to **Azure Blob Storage**, and reports to **Healthchecks.io** ([0009](decisions/0009-backups.md)). This page is the runbook: what runs, the owner's one-time setup, how to restore, and the restore drill.

| | |
|-|-|
| Recovery point | 24 hours: one backup a night |
| Recovery time | Under 2 hours, following [Restoring production](#restoring-production) |
| Retention | 7 daily, 4 weekly and 3 monthly snapshots, and nothing older than 90 days, pruned every night. So a deleted account's data leaves the backups within 90 days ([0010](decisions/0010-privacy-and-deletion.md)), even after a gap in the backups |
| Where | The `restic` container of the `passelbackups` storage account (Standard, Hot, LRS, Australia East), encrypted by restic with a password only the owner holds |
| Alerts | The Healthchecks.io check, when a night's ping is late or a run fails |

## What runs

| Piece | What it is | Where it comes from |
|-|-|-|
| `/usr/local/bin/passel-backup` | The backup and the restore, in one root-only script | [`deploy/server/passel-backup`](https://github.com/Invex-Games/passel/blob/main/deploy/server/passel-backup), put there by `install.sh` |
| `passel-backup.timer` | A systemd timer: every night at about 03:30 server time (up to 20 minutes later, at random), and at the next boot after a night the server was off. The timer uses the server's local time, but `passel-backup snapshots` prints restic's times in UTC, so a snapshot's time can differ from the schedule by the server's offset from UTC | `deploy/server/passel-backup.timer` and `.service`, installed and enabled by `install.sh` |
| `/opt/passel/backup.env` | The backup's settings and secrets, root's with mode 600 | Created by `install.sh` from `backup.env.example`, filled in by the owner |
| `/var/lib/passel-backup` | restic's cache, the last run's log, and the database saved before a production restore | Made by the script, root only |
| `restic/restic:0.20.0` | restic, run in its official image, pinned by tag and digest, so the server needs only Docker, curl and flock | Pulled by Docker on the first run |

It stays outside the compose project and the deploy gate: a deploy never starts or stops it, and nothing in `compose.yaml` or `.env` changes. Only one `passel-backup` command runs at a time (`snapshots` aside): each holds `/var/lib/passel-backup/.operation.lock` from start to end, and a second one says it is waiting and waits, for up to 3 hours.

### A night's run

`passel-backup run`, started by the timer:

1. Pings the check's `/start`.
2. Takes the deploy gate's lock, shared, so a deploy can't recreate PostgreSQL in the middle, and dumps the `passel` database from the running `postgres` container: `pg_dump --format custom`, as the superuser, which reads one consistent snapshot and keeps every object's owner and privileges. Then counts every table's rows, and releases the lock. A deploy holds the same lock, exclusively, from its first step to its last, so a dump never runs beside `db-migrate`: whichever comes second waits (a deploy for up to 15 minutes, far longer than a dump of Passel's size takes). The dump would be consistent anyway, since pg_dump reads one snapshot, but a deploy also recreates PostgreSQL, which would fail the dump.
3. Lists every file in the `files` volume but those in `tmp/`, with its SHA-256.
4. Backs up the dump, the counts, the file list and the `files` volume without `tmp/` together, as one snapshot of `/passel` for the host `passel`, tagged `nightly`. restic reads the volume read-only, with no capability but `DAC_READ_SEARCH`, which it needs because the volume belongs to the API's user with mode 700.
5. Compares the snapshot with the list, and tells files deleted meanwhile from every other error, which ends the run as failed here ([Files deleted while it runs](#files-deleted-while-it-runs)).
6. Applies the retention, `forget --keep-daily 7 --keep-weekly 4 --keep-monthly 3`, then forgets every snapshot older than 90 days, which those policies would keep after a gap in the backups (they count periods that have a snapshot, not days). Then `prune` and `restic check`.
7. Removes the dump from the server and pings the check with the end of its log, or, if any step failed, pings `/fail` with the last 10 kB of the log. The last line of a good run is `the backup succeeded; files deleted while it ran: 0`, with the night's number.

A snapshot holds:

| Path | What |
|-|-|
| `/passel/db/passel.dump` | The database, in pg_dump's custom format |
| `/passel/db/tables.tsv` | Every table's row count, taken just after the dump |
| `/passel/db/files.sha256` | Every file's checksum but those in `tmp/`, taken just before restic reads the files |
| `/passel/db/files.errors` | Only when files that were there couldn't be read for the list, and the run counted as failed: the errors |
| `/passel/db/backup.txt` | When, which release was running, and the PostgreSQL and restic versions |
| `/passel/files/` | The API's files volume, without `tmp/` |

**The files volume** holds one file per upload, named by an id, and `tmp/` for the uploads still arriving, which a restore has no use for, so a backup leaves them out. The files' names, owners and types are in the database, so the two are only of use together. When the API starts it deletes, after an hour's grace by the bytes' own age, every file that the database has no record of. So never start the API with the files of one database and another, empty one: `restore-production` replaces both before it starts the API.

The counts and the file list are what a restore is compared against. They are taken a moment apart from the dump and the files, so a row or a file written during the backup can make a restore differ slightly: the checks say so, and name what differs. A file deleted during the backup doesn't.

### Files deleted while it runs

Users delete files at any time, so a run expects some to go while it lists and reads them. It succeeds when that is all that went wrong. What happens depends on the moment:

| Deleted | In the list | In the snapshot | What the log shows |
|-|-|-|-|
| Once the dump has begun, before the listing comes to it | No | No | Nothing, and the number in the last line leaves it out |
| While the checksums are taken | No | No | `No such file or directory`, from `sha256sum` or `find` |
| After that, before restic comes to it | Yes | No | Nothing from restic; the run finds it by comparing the snapshot with the list |
| Just before restic opens it | Yes | No | `error: open ...: no such file or directory` |
| Once restic has it open | Yes | Yes | `error: incomplete metadata for ...: no such file or directory` |

The dump comes first, so it still holds the item of a file deleted at any of these moments. A restore brings that item back, and in every row but the last without its bytes ([Restoring production](#restoring-production), step 4).

Any other error fails the run and pings `/fail`: a file that is there but can't be read, an I/O error, a wrong password, no snapshot saved, or a failed dump. restic exits with 3 both for a deleted file and for an unreadable one, so the run doesn't go by that. It counts a file as deleted only if the error says exactly that it doesn't exist, or it is listed but not in the snapshot, and, in both cases, it is gone from the volume when the run looks again. A run that fails on a file has still saved its snapshot, with everything that could be read, and stops before the retention, so it forgets no earlier one.

When listed files are missing from the snapshot because they were deleted, the run tags the snapshot `files-deleted=<how many>`, which `passel-backup snapshots` shows. A restore may run on another machine, without the log, and that tag is how it tells these files from ones that restic couldn't read. Adding the tag gives the snapshot a new id: the log's `snapshot ... saved` has the old one, and the line about the listed files has both.

## The owner's one-time setup

After this change is merged, on the server, with the values from step 9 of the [owner's checklist](setup/owner-checklist.md) in the password manager:

1. **Install it,** from the clone the deploy uses:

   ```bash
   cd ~/passel && git pull && sudo bash deploy/server/install.sh
   ```

   Besides what it already installs, it puts `passel-backup` in `/usr/local/bin`, installs and enables `passel-backup.timer`, and creates `/opt/passel/backup.env` from `backup.env.example`, mode 600, if there is none. It now also checks that curl is installed.

2. **Create the Healthchecks.io check.** In a Healthchecks.io project, add a check named `passel-backup`: schedule **Cron**, `30 3 * * *`, the server's time zone, grace time **2 hours** (the run starts up to 20 minutes late and takes minutes). Add the owner's email or phone as its notification. Copy its ping URL, `https://hc-ping.com/<uuid>`.

3. **Fill in `/opt/passel/backup.env`** (`sudo nano /opt/passel/backup.env`). Each value goes after the `=` exactly as it is, with no quotes:

   | Value | From |
   |-|-|
   | `RESTIC_REPOSITORY` | Leave it: `azure:restic:/` |
   | `RESTIC_PASSWORD` | The restic password in the password manager |
   | `AZURE_ACCOUNT_NAME` | Leave it: `passelbackups` |
   | `AZURE_ACCOUNT_SAS` | The Blob SAS token in the password manager, with or without its leading `?` |
   | `HEALTHCHECKS_PING_URL` | The check's ping URL |

   The file is separate from `.env` on purpose: Docker Compose reads `.env` on every deploy and expands `$` in it, and the restic password may hold one. Check it stays root's with mode 600; `passel-backup` refuses to run otherwise.

4. **Create the repository,** once:

   ```bash
   sudo passel-backup init
   ```

   It asks restic to create its repository in the `restic` container. If it reports that the repository already exists, someone ran it before: don't run it again, and check the password is the one in the password manager.

5. **The first backup,** now rather than waiting for the night:

   ```bash
   sudo systemctl start passel-backup && journalctl -u passel-backup -n 50
   ```

   The Healthchecks.io check turns green. Then `sudo passel-backup snapshots` lists one snapshot.

6. **The first restore drill,** below, the same day: a backup nobody has restored is not yet a backup.

## Looking at it

| What | How, on the server |
|-|-|
| When the timer runs next, and ran last | `systemctl list-timers passel-backup.timer` |
| The runs' output | `journalctl -u passel-backup` |
| The last run's log | `sudo cat /var/lib/passel-backup/last-run.log` |
| The snapshots (restic prints their times in UTC, not the server's local time) | `sudo passel-backup snapshots` |
| A backup now | `sudo systemctl start passel-backup` |

## Restoring

Both kinds of restore take a snapshot's id from `sudo passel-backup snapshots`, or `latest`. restic checks each file it restores against the snapshot (`restore --verify`), and the restore then compares what it restored with the counts and checksums the backup recorded, and checks that the `passel` schema and everything in it belong to `passel_owner`.

Files that the snapshot's `files-deleted` tag accounts for don't count as a difference: the restore names them and says why they are missing. If more files are missing than the tag says, or there is no tag, it is a difference. Then either that run failed because it couldn't read them, which its Healthchecks.io ping says, or the snapshot is from before `passel-backup` added the tag, and they may simply have been deleted. A snapshot with a `files.errors` always counts as different, and the restore prints which files the backup couldn't read.

Snapshots from before `passel-backup` left `tmp/` out hold unfinished uploads. They restore as they are, but aren't compared, since an upload changes while it arrives. The API deletes them once they are an hour old.

### Restoring to a scratch database

```bash
sudo passel-backup restore-scratch            # the latest snapshot
sudo passel-backup restore-scratch 1a2b3c4d   # a given one
sudo passel-backup restore-scratch --keep latest
```

It restores the snapshot into `/var/lib/passel-backup/restore`, starts a throwaway PostgreSQL 18 container, `passel-restore-scratch`, with the two roles and no logins, restores the dump into it, and prints each table's rows at backup time beside the restored ones. Then it compares the restored files with the backup's checksums. Production isn't touched: nothing stops, and nothing connects to production's database. It ends with "the scratch restore matches the backup", or says which checks differ, and exits non-zero.

Afterwards it removes the container and the restored files, unless `--keep` is given: then look around with `sudo docker exec -it passel-restore-scratch psql -U postgres passel` and in `/var/lib/passel-backup/restore/passel/files`, and remove both with the command it prints (`docker rm -f -v`, so the container's data volume goes too). The restored files hold users' data: remove them when done.

### Restoring production

Only when production's data is lost or damaged. It replaces the database and the files with the snapshot's, so everything written since that snapshot is gone.

1. **Choose the snapshot.** `sudo passel-backup snapshots`. If unsure which is good, restore it to a scratch database first, with `--keep`, and look.
2. **Make sure a release is deployed.** The restore runs on the current release, `/opt/passel/release.env`. On a rebuilt server, do the deploy's [one-time steps](deploying.md#the-owners-one-time-steps) and a first deploy first, then restore into it.
3. **Restore:**

   ```bash
   sudo passel-backup restore-production latest
   ```

   It asks for the word `replace` (or takes `--yes`), then, holding the deploy gate's lock, so no deploy runs meanwhile:
   1. restores the snapshot to `/var/lib/passel-backup/restore`;
   2. stops the API and the web app;
   3. saves the database as it is, if it can still be dumped, as `/var/lib/passel-backup/before-restore-<time>.dump`;
   4. drops the `passel` database and creates it empty;
   5. runs `db-roles`, which makes `passel_owner` the owner again and sets both roles' passwords from `.env`;
   6. restores the dump as the superuser, every object keeping its owner, `passel_owner`, and its privileges, and compares the row counts and the owners with what the backup recorded;
   7. runs the current release's `db-migrate`, which adds anything newer than the snapshot's schema and grants `passel_api` its privileges ([The database schema](database.md));
   8. replaces everything in the `files` volume with the snapshot's files, owned by the API's user, mode 700, and compares them with the backup's checksums;
   9. if every check matched, starts the API and the web app, and waits for both to be healthy.

   If a step fails it stops there, with the API and the web app stopped: fix the cause and run it again, which starts over from step 1.

   If a check fails or finds a difference, it stops before step 9, with the API and the web app stopped and the restored snapshot kept in `/var/lib/passel-backup/restore`, and says which. A row or a file written while the backup ran explains a small difference: one more or fewer row in a table, a file that isn't listed. Anything larger means the snapshot isn't what the backup recorded: look at it with a scratch restore before going on. To accept the differences, run the restore again with `--accept-differences`, which goes through to step 9 and reports what it accepted.
4. **Check** `https://passel.link/api/health`, and sign in. If users deleted files while the backup ran, those items may be back without their bytes, because the database was dumped first. The restore names the ones in the backup's list. It can't name one deleted before it was listed, so there can be such an item even when every check matched. Downloading one answers 404 and logs an Error, which alerts, until its user deletes the item again.
5. **Remove the saved dump** once all is well: `sudo rm /var/lib/passel-backup/before-restore-*.dump`. It holds users' data, and isn't covered by the 90-day retention.

## The restore drill

Decision 0009's drill: restore the latest backup into a fresh Compose stack on another machine, compare counts and sample files, and write it down. The first one follows the first backup; then every six months, with a calendar reminder.

The fresh stack is the local stack, which runs the production deploy on a developer's machine ([What the local run covers](deploying.md#what-the-local-run-covers)), and the restore is `restore-production`, in the script's test mode, against that stack instead of `/opt/passel`. So the drill rehearses [Restoring production](#restoring-production) step for step, with the API starting on the restored data, and production is never touched.

On a developer's machine with Docker, bash and the .NET SDK (Linux, macOS, or Windows with Git Bash), not the server:

1. **On the server, note what there is now,** to compare with:

   ```bash
   sudo docker exec passel-postgres-1 psql -U postgres -d passel -c \
     "select relname, n_live_tup from pg_stat_user_tables order by 1"
   sudo passel-backup snapshots
   ```

2. **Start a fresh stack,** from a clone of the repository at `main`:

   ```bash
   bash deploy/test/local-stack.sh
   ```

   It builds two local releases, deploys both and rolls back, and leaves the first running, on a database with Passel's schema and no data.

3. **Give it the backup's settings:** create `.tools/local-stack/root/backup.env`, readable only by you, with the server's values but `HEALTHCHECKS_PING_URL` left out, so the drill doesn't ping the check.

4. **Restore the latest snapshot into it,** and time it:

   ```bash
   time PASSEL_BACKUP_TEST_ROOT=.tools/local-stack/root bash deploy/server/passel-backup restore-production --yes latest
   ```

   It downloads the snapshot from Azure and runs every step of a production restore on the local stack: `db-roles`, the dump, `db-migrate`, the files, the checks of counts, owners and files, and the API and the web app started and healthy.

5. **Compare.** Its table of counts against the server's from step 1: they differ only by what was written since the night. Then the API on the restored data:

   ```bash
   curl --connect-to passel.link:443:127.0.0.1:8443 --cacert .tools/local-stack/caddy-root.crt https://passel.link/api/health
   ```

   (Git Bash's curl on Windows also needs `--ssl-no-revoke`.) It answers `healthy`.

   And three or four files, from the restored volume:

   ```bash
   docker run --rm -v passel-gatetest_files:/files:ro alpine sh -c 'find /files -type f | head; cat "$(find /files -type f | head -n 1)" | head -c 200'
   ```

6. **Time:** step 4's time, plus a first deploy on a rebuilt server, is the recovery time, and must stay under 2 hours.
7. **Clean up:** `bash deploy/test/local-stack.sh down`, which removes the stack, its volumes and `.tools/local-stack`, `backup.env` included. They hold users' data and the secrets.
8. **Write it down** in [Restore drills](#restore-drills) below: the date, the snapshot, how long, what was compared, and anything that went wrong. Commit it in a pull request.

A quicker check needs no stack: `restore-scratch` in test mode, with `backup.env` in a directory of your own (`PASSEL_BACKUP_TEST_ROOT=~/passel-drill bash deploy/server/passel-backup restore-scratch latest`), restores into a throwaway PostgreSQL and compares, but starts no API. On Linux, what it keeps with `--keep` belongs to root or to the API's user: remove it with `sudo`.

### Restore drills

| Date | Snapshot | Time | Compared | Notes |
|-|-|-|-|-|
| | | | | The first drill is the owner's, after the first backup |

## Changing it

- **The retention** is `RETENTION` and `MAX_AGE_DAYS` in `passel-backup`. A longer one breaks the 90 days the privacy policy states.
- **restic** is pinned by tag and digest, as `RESTIC_IMAGE` in `passel-backup` and `restic_image` in the tests: change both, with the new tag's index digest (`docker buildx imagetools inspect restic/restic:<tag>`). The scratch restore's `postgres:18` follows `compose.yaml`, by tag only. A new version changes nothing in the repository's format without saying so in its changelog: check it, then run the tests. They also check restic's messages about deleted files, which `GONE_PATTERNS` in `passel-backup` matches word for word: a changed one would make a deleted file fail the night again.
- **The SAS token** expires with its stored access policy each December ([0014](decisions/0014-owner-only-steps.md)). Moving the policy's expiry on keeps the same token. A new token goes into `backup.env`, and the next run uses it.
- **The restic password** can't change in place: `restic key add` and `restic key remove` change it, through `docker run` with the same settings. Keep the old one until the new one has opened the repository.

Like the rest of `deploy/server/`, the script and units reach the server only through `install.sh` ([Changing the server's files](deploying.md#changing-the-servers-files)).

## What the tests cover

`bash deploy/test/backup-tests.sh` needs Docker, and runs as an ordinary user on Linux and on Windows with Git Bash (macOS is untested). It runs `passel-backup` in its test mode against a throwaway PostgreSQL 18 and a restic repository in a local directory instead of Azure, with a fake curl that records the pings:

- `backup.env`'s parsing, with a SAS token's `&`, `%`, `=` and leading `?`, and a password with `$` and quotes; what it refuses;
- `init` and `run`: the snapshot's contents, the `/start` and success pings, and the dump removed afterwards;
- `restore-scratch` after the live data changed: counts, owners and files match the backup;
- files that change during a run, each at a moment the tests force: one deleted while the checksums are taken, one between them and restic, and one while restic has it open, in a run that succeeds and counts all three; an unfinished upload, which is left out; and an unreadable file and a wrong password, which fail the run and ping `/fail`;
- `restore-scratch` of those snapshots: it matches after the deletions and names the missing file, reports the unreadable one as a difference, and matches a snapshot that holds `tmp/`;
- which errors of restic and the listing say that a file is gone, on the messages as they print them. restic's error for a file deleted just before it opens it is tested only here: that moment is too short to force;
- a run with PostgreSQL down: it fails and pings `/fail` with the reason; a run with no ping URL succeeds and warns; on Linux, a second command waits for the first's lock;
- a SAS signature in the log is redacted;
- the retention, on 120 nights of earlier snapshots: 7 to 14 remain, none older than 90 days; and after a gap, with 8 old snapshots a month apart: only the new one remains;
- the scratch restore leaves no Docker volume behind.

With the local stack running (`bash deploy/test/local-stack.sh`), it also runs `restore-production` on it: it backs up while a file is deleted, changes the rows and the files, restores, and checks that they are back, that `passel_api` can use the restored tables, and that the API is healthy. A snapshot whose recorded counts don't match its dump stops the restore with the API stopped, until `--accept-differences`.

Neither covers Azure, the SAS token, Healthchecks.io itself, systemd or sudo: the owner's first backup and first drill prove those. `TestDeploy` runs these tests, locally and in CI, and lints `passel-backup` and the tests with shellcheck. CI has no local stack, so it skips `restore-production`.
