#!/usr/bin/env bash
# Installs, or updates, Passel's server side from a checkout of the repository (docs/deploying.md). Run it as root on
# the server, from the repository's root:
#
#   sudo bash deploy/server/install.sh
#
# It installs the deploy gate as /usr/local/bin/passel-deploy-gate, its sudoers rule, and the compose project's files
# in /opt/passel: compose.yaml, db-roles.sh, roles.sql, env.example and backup.env.example. It creates the
# passel-edge network the server's Caddy shares with Passel, and /opt/passel/.env from env.example when there is none,
# for the owner to fill in. It installs the backup as /usr/local/bin/passel-backup, with its systemd service and the
# timer that runs it every night, which it enables, and /opt/passel/backup.env from backup.env.example when there is
# none (docs/backups.md). It never changes an existing .env or backup.env, starts no container and deploys nothing.
# Running it again changes only the files that changed.
set -euo pipefail
umask 022

readonly ROOT=/opt/passel
readonly DEPLOY_USER=passel-deploy
readonly NETWORK=passel-edge

die() {
    echo "install.sh: $*" >&2
    exit 1
}

[[ $EUID -eq 0 ]] || die "run it as root: sudo bash deploy/server/install.sh"

source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$source_dir/../.." && pwd -P)
roles_sql=$repo/src/Passel.Api/Database/roles.sql

for file in passel-deploy-gate sudoers compose.yaml db-roles.sh env.example passel-backup passel-backup.service \
    passel-backup.timer backup.env.example; do
    [[ -f $source_dir/$file ]] || die "$source_dir/$file is missing; run it from a checkout of the repository"
done
[[ -f $roles_sql ]] || die "$roles_sql is missing; run it from a checkout of the repository"

id "$DEPLOY_USER" >/dev/null 2>&1 || die "the user $DEPLOY_USER does not exist"
command -v docker >/dev/null || die "docker is not installed"
docker compose version >/dev/null 2>&1 || die "the Docker Compose plugin is not installed"
command -v visudo >/dev/null || die "sudo is not installed"
command -v flock >/dev/null || die "flock (util-linux) is not installed"
command -v curl >/dev/null || die "curl is not installed"
command -v systemctl >/dev/null || die "systemd is not running here"

# The gate: root's, and nobody else may change it
install -o root -g root -m 0755 "$source_dir/passel-deploy-gate" /usr/local/bin/passel-deploy-gate
echo "Installed /usr/local/bin/passel-deploy-gate"

# The sudoers rule, checked before it goes in place: a broken file in sudoers.d would break sudo itself
staged=$(mktemp)
trap 'rm -f "$staged"' EXIT
install -o root -g root -m 0440 "$source_dir/sudoers" "$staged"
visudo --check --quiet --file "$staged" >/dev/null || die "the sudoers rule failed visudo's check; nothing installed"
mv -f "$staged" /etc/sudoers.d/passel-deploy
echo "Installed /etc/sudoers.d/passel-deploy"

# The compose project. Only root can enter it: .env holds the secrets, and the deploy user has no business here
install -d -o root -g root -m 0700 "$ROOT"
install -o root -g root -m 0644 "$source_dir/compose.yaml" "$ROOT/compose.yaml"
install -o root -g root -m 0644 "$source_dir/db-roles.sh" "$ROOT/db-roles.sh"
install -o root -g root -m 0644 "$roles_sql" "$ROOT/roles.sql"
install -o root -g root -m 0644 "$source_dir/env.example" "$ROOT/env.example"
install -o root -g root -m 0644 "$source_dir/backup.env.example" "$ROOT/backup.env.example"
echo "Installed compose.yaml, db-roles.sh, roles.sql, env.example and backup.env.example in $ROOT"

if [[ ! -f $ROOT/.env ]]; then
    install -o root -g root -m 0600 "$source_dir/env.example" "$ROOT/.env"
    echo "Created $ROOT/.env from env.example: fill in every value before the first deploy"
fi

if [[ ! -f $ROOT/backup.env ]]; then
    install -o root -g root -m 0600 "$source_dir/backup.env.example" "$ROOT/backup.env"
    echo "Created $ROOT/backup.env from backup.env.example: fill in every value, then run: passel-backup init"
fi

# The backup, and the timer that runs it every night. Until backup.env is filled in, each night's run fails and says
# so in the journal (journalctl -u passel-backup)
install -o root -g root -m 0755 "$source_dir/passel-backup" /usr/local/bin/passel-backup
install -o root -g root -m 0644 "$source_dir/passel-backup.service" /etc/systemd/system/passel-backup.service
install -o root -g root -m 0644 "$source_dir/passel-backup.timer" /etc/systemd/system/passel-backup.timer
systemctl daemon-reload
systemctl enable --now passel-backup.timer
echo "Installed /usr/local/bin/passel-backup, and enabled passel-backup.timer"

if ! docker network inspect "$NETWORK" >/dev/null 2>&1; then
    docker network create "$NETWORK" >/dev/null
    echo "Created the Docker network $NETWORK"
fi

# Membership of the docker group is root on the server, which the gate exists to avoid
if id -nG "$DEPLOY_USER" | tr ' ' '\n' | grep -qx docker; then
    echo "install.sh: warning: $DEPLOY_USER is in the docker group; remove it with: gpasswd -d $DEPLOY_USER docker" >&2
fi

echo "Done. Next steps are in docs/deploying.md, and the backups are in docs/backups.md."
