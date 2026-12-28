#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_root="${OBELISK_MIGRATION_SOURCE_ROOT:-$repo_root}"
image="${OBELISK_TEST_MARIADB_IMAGE:-mariadb:latest}"

if ! command -v docker >/dev/null 2>&1; then
    echo "Docker is required for the MariaDB migration integration test." >&2
    exit 2
fi
if ! command -v lua5.4 >/dev/null 2>&1; then
    echo "Lua 5.4 is required for the MariaDB migration integration test." >&2
    exit 2
fi
if [[ ! -f "$source_root/modules/registry.json" || ! -f "$source_root/plugins/registry.json" ]]; then
    echo "Set OBELISK_MIGRATION_SOURCE_ROOT to a locally provisioned framework tree containing modules/registry.json and plugins/registry.json." >&2
    exit 2
fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "MariaDB image '$image' is not cached. The test never pulls images; provision it separately before running." >&2
    exit 2
fi

container="obelisk-migration-integration-${$}"
root_password="obelisk_test_${$}_mariadb"

cleanup() {
    docker rm -f "$container" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

docker run --pull=never --network none --name "$container" \
    -e "MARIADB_ROOT_PASSWORD=$root_password" \
    --tmpfs /var/lib/mysql:rw,nosuid,noexec,size=768m \
    --tmpfs /run/mysqld:rw,nosuid,noexec,size=32m \
    -d "$image" >/dev/null

ready=0
for _ in $(seq 1 60); do
    if docker exec -e "MYSQL_PWD=$root_password" "$container" \
        mariadb --batch --skip-column-names -uroot --execute 'SELECT 1' >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 1
done
if [[ "$ready" != 1 ]]; then
    echo "Disposable MariaDB did not become ready." >&2
    docker logs "$container" >&2 || true
    exit 1
fi

export OBELISK_TEST_DB_CONTAINER="$container"
export OBELISK_TEST_DB_PASSWORD="$root_password"
export OBELISK_MIGRATION_SOURCE_ROOT="$source_root"
lua5.4 "$repo_root/tests/mariadb_migration_integration.lua"
