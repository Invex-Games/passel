#!/usr/bin/env bash
# The db-roles service (compose.yaml): runs roles.sql as the superuser, then sets the passwords of passel_owner and
# passel_api from the server's .env. It runs on every deploy and changes nothing that is already right.
#
# psql reads the passwords from its environment with \getenv, never from its command line, which any user of the
# host can see, and quotes them as literals with :'name'.
set -euo pipefail

: "${PASSEL_OWNER_DB_PASSWORD:?PASSEL_OWNER_DB_PASSWORD is not set}"
: "${PASSEL_API_DB_PASSWORD:?PASSEL_API_DB_PASSWORD is not set}"

psql --no-psqlrc --quiet --set ON_ERROR_STOP=1 --file /passel/roles.sql

psql --no-psqlrc --quiet --set ON_ERROR_STOP=1 <<'SQL'
\getenv owner_password PASSEL_OWNER_DB_PASSWORD
\getenv api_password PASSEL_API_DB_PASSWORD
alter role passel_owner password :'owner_password';
alter role passel_api password :'api_password';
SQL

echo "db-roles: passel_owner and passel_api are up to date"
