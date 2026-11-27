#!/bin/bash
# Runs once from /docker-entrypoint-initdb.d on first init of an empty data dir.
# Creates the NON-superuser application role and its database. No password in git:
# NEXA_APP_PASSWORD comes from .env.pg. The password is passed as a psql variable
# (:'apppw' is quoted by psql), never interpolated into the shell string.
set -euo pipefail
: "${NEXA_APP_PASSWORD:?NEXA_APP_PASSWORD must be set in .env.pg}"
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  --set=apppw="$NEXA_APP_PASSWORD" <<'SQL'
CREATE ROLE nexa_app LOGIN PASSWORD :'apppw' NOSUPERUSER NOCREATEDB NOCREATEROLE CONNECTION LIMIT 40;
CREATE DATABASE nexa_nexa OWNER nexa_app;
REVOKE CONNECT ON DATABASE nexa_nexa FROM PUBLIC;
-- default databases are connectable by everyone: close them to non-superusers
REVOKE CONNECT ON DATABASE postgres FROM PUBLIC;
REVOKE CONNECT ON DATABASE template1 FROM PUBLIC;
SQL
