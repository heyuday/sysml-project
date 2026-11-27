# shellcheck shell=bash
# PostgreSQL helpers for Slurm jobs. Source after env.sh.
# Same server as the laptop/cloud setups: 127.0.0.1:55440, superuser bench/bench, databases shop + tpch.
# The data dir lives on $SCRATCH and is used by ONE job at a time (pg_up refuses if another running job owns it).

pg_init() {  # create the cluster once
  [ -f "$PGDATA/PG_VERSION" ] && return 0
  mkdir -p "$PGDATA" && chmod 700 "$PGDATA"
  local pw; pw=$(mktemp); echo bench > "$pw"
  initdb -D "$PGDATA" -U bench --pwfile="$pw" --auth-local=trust --auth-host=scram-sha-256 \
    -E UTF8 --locale=C >/dev/null
  rm -f "$pw"
  {
    echo "port = 55440"
    echo "listen_addresses = '127.0.0.1'"
    echo "unix_socket_directories = '/tmp'"   # node-local; sockets on Lustre are unreliable
    # the contrib module (used by the tests) sits in lib/ or lib/postgresql/ depending on the build
    if [[ -e $AGENTSQL_PG_ENV/lib/pg_stat_statements.so || -e $AGENTSQL_PG_ENV/lib/postgresql/pg_stat_statements.so ]]; then
      echo "shared_preload_libraries = 'pg_stat_statements'"
      echo "pg_stat_statements.track = all"
    fi
  } >> "$PGDATA/postgresql.conf"
  echo "initialized $PGDATA (default Postgres 16 settings otherwise)"
}

pg_up() {  # $@ = extra server options, e.g. "-c fsync=off"
  local owner_file=$AGENTSQL_DATA/pg.owner owner
  owner=$(cat "$owner_file" 2>/dev/null || true)
  if [[ -n $owner && $owner != "${SLURM_JOB_ID:-}" ]] && squeue -h -j "$owner" -t R 2>/dev/null | grep -q .; then
    echo "ERROR: $PGDATA is in use by running job $owner"; return 1
  fi
  echo "${SLURM_JOB_ID:-login}" > "$owner_file"
  rm -f "$PGDATA/postmaster.pid"   # stale from a killed job on another node
  pg_ctl -D "$PGDATA" -l "$AGENTSQL_DATA/logs/postgres-${SLURM_JOB_ID:-login}.log" -o "$*" -w start >/dev/null
  pg_isready -h 127.0.0.1 -p 55440
}

pg_down() {
  pg_ctl -D "$PGDATA" -m fast -w stop >/dev/null 2>&1 || true
  sync
}
