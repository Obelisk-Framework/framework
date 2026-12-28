#!/usr/bin/env bash
set -e

for spec in tests/*_spec.lua; do
    lua5.4 "$spec"
done
