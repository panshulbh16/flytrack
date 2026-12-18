#!/usr/bin/env bash
# Shared safety boundary for destructive local database tests. No eval or connection-string execution.
flytrack_require_test_database() {
  if [[ ! ${DB:-} =~ ^flytrack_[a-zA-Z0-9_]+$ ]] || (( ${#DB} > 54 )); then
    echo "Refusing database name: use a disposable flytrack_* identifier (maximum 54 characters)." >&2
    return 1
  fi
  local remote=no value previous='' argument
  for value in "${PGHOST:-}" "${PGHOSTADDR:-}"; do
    case "$value" in ''|localhost|127.0.0.1|::1|/*) ;; *) remote=yes ;; esac
  done
  # libpq service profiles and URIs can conceal a remote host; require explicit authorization.
  [[ -z ${PGSERVICE:-} && -z ${PGSERVICEFILE:-} ]] || remote=yes
  local -a psql_args
  read -r -a psql_args <<< "${PSQL:-psql}"
  for argument in "${psql_args[@]}"; do
    if [[ $previous == -h || $previous == --host ]]; then
      case "$argument" in localhost|127.0.0.1|::1|/*) ;; *) remote=yes ;; esac
    fi
    case "$argument" in
      --host=*) value=${argument#--host=}; case "$value" in localhost|127.0.0.1|::1|/*) ;; *) remote=yes ;; esac ;;
      *postgres://*|*postgresql://*|*host=*|*service=*|*dbname=*) remote=yes ;;
      -h?*) value=${argument#-h}; case "$value" in localhost|127.0.0.1|::1|/*) ;; *) remote=yes ;; esac ;;
    esac
    previous=$argument
  done
  if [[ $remote == yes && ( ${FLYTRACK_ALLOW_REMOTE_TEST_DB:-} != yes || ${FLYTRACK_DISPOSABLE_DB:-} != yes ) ]]; then
    echo 'Refusing nonlocal/opaque PostgreSQL target. Remote tests require FLYTRACK_ALLOW_REMOTE_TEST_DB=yes and FLYTRACK_DISPOSABLE_DB=yes.' >&2
    return 1
  fi
}
