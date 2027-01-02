#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  printf 'Usage: %s {lua|js}\n' "$0" >&2
  exit 2
fi

case "$1" in
  lua)
    interpreter=lua5.4
    file_predicate=(-name '*.lua')
    ;;
  js)
    interpreter=node
    file_predicate=( '(' -name '*.js' -o -name '*.mjs' -o -name '*.cjs' ')' )
    ;;
  *)
    printf 'Unknown test language: %s\nUsage: %s {lua|js}\n' "$1" "$0" >&2
    exit 2
    ;;
esac

specs=$(find tests -type f "${file_predicate[@]}" \
  ! -path 'tests/support/*' \
  ! -path 'tests/mariadb_migration_integration.lua' \
  -print | LC_ALL=C sort)

if [[ -z "$specs" ]]; then
  printf 'No %s test files found under tests/\n' "$1" >&2
  exit 1
fi

while IFS= read -r spec; do
  printf 'Running %s\n' "$spec"
  "$interpreter" "$spec"
done <<< "$specs"
