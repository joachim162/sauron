#!/usr/bin/env bash
set -euo pipefail

ROLE="${1:-runner}"
shift || true

export SAURON_DB_HOST="${SAURON_DB_HOST:-postgres}"
export SAURON_DB_PORT="${SAURON_DB_PORT:-5432}"
export SAURON_DB_USER="${SAURON_DB_USER:-sauron_test}"
export SAURON_DB_PASSWORD="${SAURON_DB_PASSWORD:-sauron_test_pass}"

export PGHOST="$SAURON_DB_HOST"
export PGPORT="$SAURON_DB_PORT"
export PGUSER="$SAURON_DB_USER"
export PGPASSWORD="$SAURON_DB_PASSWORD"

wait_for_postgres() {
  local i
  for i in $(seq 1 40); do
    if pg_isready -h "$SAURON_DB_HOST" -p "$SAURON_DB_PORT" -U "$SAURON_DB_USER" -d postgres >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "[behavioral-entrypoint] PostgreSQL not ready after 40s" >&2
  exit 1
}

init_db_if_needed() {
  local dbname="$1"
  [[ $SAURON_DB_HOST == postgres && $SAURON_DB_USER == sauron_test && $dbname =~ ^sauron_(api|legacy)$ ]] || { echo 'Not a dedicated behavioral DB' >&2; exit 1; }

  if ! psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='${dbname}'" | grep -q 1; then
    psql -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${dbname}\" OWNER \"${SAURON_DB_USER}\";" >/dev/null
  fi

  local table_count
  table_count="$(psql -d "$dbname" -tAc "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public';" | tr -d '[:space:]')"
  if [ "${table_count:-0}" -eq 0 ]; then
    echo "[behavioral-entrypoint] Initializing schema in database '${dbname}'..."
    SAURON_DB_NAME="$dbname" bash -c 'echo y | /usr/local/sauron/createtables' >/dev/null
    psql -d "$dbname" -v ON_ERROR_STOP=1 -f /srv/sauron/sql/bff_sessions.sql >/dev/null
    psql -d "$dbname" -v ON_ERROR_STOP=1 -f /srv/sauron/sql/personal_access_tokens.sql >/dev/null
    psql -d "$dbname" -v ON_ERROR_STOP=1 -f /srv/sauron/sql/unallocated_subnets.sql >/dev/null
    psql -d "$dbname" -v ON_ERROR_STOP=1 -c "TRUNCATE TABLE acls, root_servers RESTART IDENTITY CASCADE;" >/dev/null
    psql -d "$dbname" -v ON_ERROR_STOP=1 -f /srv/sauron/tests/behavioral/fixtures/base_seed.sql >/dev/null
    echo "[behavioral-entrypoint] Database '${dbname}' initialized."
  fi
}

wait_for_postgres

case "$ROLE" in
  legacy-cgi)
    export SAURON_DB_NAME="${SAURON_DB_NAME:-sauron_legacy}"
    init_db_if_needed "$SAURON_DB_NAME"
    rm -f /var/run/apache2/behavioral-cgisock.*
    exec /usr/sbin/apache2ctl -D FOREGROUND
    ;;
  rest-api)
    export SAURON_DB_NAME="${SAURON_DB_NAME:-sauron_api}"
    init_db_if_needed "$SAURON_DB_NAME"
    cd /srv/sauron/sauron_api
    exec perl /srv/sauron/sauron_api/script/sauron_api daemon -l http://*:3000
    ;;
  runner)
    init_db_if_needed "${SAURON_LEGACY_DB:-sauron_legacy}"
    init_db_if_needed "${SAURON_API_DB:-sauron_api}"
    if [ "$#" -gt 0 ]; then
      exec "$@"
    fi
    exec prove -lv /srv/sauron/tests/behavioral/t
    ;;
  *)
    exec "$ROLE" "$@"
    ;;
esac
