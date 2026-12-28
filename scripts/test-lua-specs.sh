#!/usr/bin/env bash
set -euo pipefail

specs=$(find tests -type f -name '*_spec.lua' -print | sort)

if [[ -z "$specs" ]]; then
  echo "No Lua spec files found under tests/" >&2
  exit 1
fi

while IFS= read -r spec; do
  printf 'Running %s\n' "$spec"
  lua5.4 "$spec"
done <<< "$specs"
