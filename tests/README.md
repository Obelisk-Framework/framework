# Tests

Unit tests for the parts of Obelisk that are **pure Lua logic** and therefore
runnable without a FiveM server.

## Running

Requires a standalone Lua 5.4 interpreter:

```bash
npm test          # Lua suite, package specs, and web unit tests
lua5.4 tests/orm_spec.lua
```

The normal `npm test` command also runs the manifest glob/load-order, bootstrap
preflight and registry, migration registry/runner, database readiness, and
schema safety regression specs. The MariaDB container integration remains a
separate opt-in command because it needs Docker and a cached image.

## MariaDB migration integration

The integration test uses the cached `mariadb:latest` image, Lua 5.4, and
Docker. It starts one network-isolated container with tmpfs-only database
storage, publishes no port, and removes that container on exit. It never pulls
an image. The migration sources come from a locally provisioned framework tree
that contains `modules/registry.json` and `plugins/registry.json`:

```bash
OBELISK_MIGRATION_SOURCE_ROOT=/path/to/framework \
OBELISK_TEST_PACKAGE_ROOT_OBLSK_ORGANIZATIONS=/path/to/oblsk_organizations \
OBELISK_TEST_PACKAGE_ROOT_OBLSK_CARDEALER=/path/to/oblsk_cardealer \
OBELISK_TEST_PACKAGE_ROOT_OBLSK_SHOP=/path/to/oblsk_shop \
tests/mariadb_migration_integration.sh
```

Package override variables are optional; without them, packages resolve under
`$OBELISK_MIGRATION_SOURCE_ROOT/modules` and `plugins`. The test runs all
registered migrations from that tree on a fresh database and again on the same
database, then checks a missing garage dependency, migration marker behavior,
shop restock data backfill, dealer interaction ownership backfill, and removal
of a server-named legacy foreign key. Set `OBELISK_TEST_MARIADB_IMAGE` only to
another already cached MariaDB image.

For a focused local run, set `OBELISK_TEST_MARIADB_CASES` to a comma-separated
subset of `fresh_and_repeat`, `missing_garage_retry`, `restock_backfill`,
`dealer_owner_backfill`, `legacy_fk_drop_order`, and
`medic_timestamp_contract`. With no selection, all cases run.

The pre-fix source snapshot listed 9 modules and 40 plugins; 34 packages had
migration registries with 188 registered migration names including core. The
staged source tree currently used for integration checks still lists 9 modules
and 40 plugins, with 34 registered packages and 190 migration names after the
new core registry entries. The script derives package and migration counts at
runtime, so outputs from other local source trees may differ. It fails when a
listed migration file is missing.

The integration matrix is a local composition, not a claim about one upstream
revision. The framework package list comes from the provisioned
`feat/weather-service` tree at `78592d2`. For each selected package, the test
reads that package root's own `server/migrations.json` and its migration files.
The validation overrides used for affected packages are organizations
`origin/master` `53b2b23`, garage clean main snapshot `b25cc109`, and shop
`origin/master` `54b74eb`; the garage snapshot's `server/migrations.json` and
migration files match available `origin/main` `ce02430`. The cardealer
override applies the FK-order fix on current `feat/state-bags` `f75a86d`;
default `master` `f2a3ba7` does not schedule that migration. Safe and billard
overrides apply the fix on their current `feat/state-bags` heads (`d2211ec`
and `012a269`). The globalmarket override applies it on current
`feat/state-bags` `72e99b3`. The corresponding default `master` registries do
not contain those migrations, so the validation deliberately targets the
provisioned feature composition. The cardealer, safe, billard, and
globalmarket companion PRs are linked from framework PR #39.

The separate medic WeatherBridge unit test validates SQL local timestamps and
mysql2 ISO UTC timestamps under both UTC and a non-UTC timezone.

The runner exits non-zero if any test fails, so it works in CI.

## What is covered

`tests/orm_spec.lua` exercises the ORM layer's string/logic code:

- `Database.escape` — value escaping
- `Database.prepareQuery` — placeholder substitution (incl. regression tests
  for the `%`-in-value and repeated-`?` substitution bugs)
- `QueryBuilder:toSql` / `insert` / `update` / `delete` — generated SQL + params
- `Schema.create` — generated `CREATE TABLE` DDL
- `BaseModel:createSync` — `created_at` / `updated_at` are written as
  `DATETIME`-formatted strings
- `Database.transaction` — statements are collected in order, a callback error
  aborts before commit, and the manual fallback wraps them in
  `START TRANSACTION` / `COMMIT` (or `ROLLBACK` on failure)

The migration and startup regression specs verify that all tracked core
migrations are registered, plugin streams merge chronologically, migration
failures stop without a completion marker, malformed required registries stop
before schema DDL, and database-dependent services wait until bootstrap marks
the database ready. Schema coverage includes long identifiers, exact retry
definitions, safe FK/index/column drop order, and the legacy `getSync` API.

`tests/obelisk_spec.lua` exercises `core/shared/Obelisk.lua`'s side-detection
and error-throwing logic, ensuring it correctly routes events (emit/on/emitServer/
emitClient/onServer/onClient) and throws appropriate errors when methods are
called from the wrong side (client or server).

`tests/action_service_spec.lua` exercises `ActionService.register`'s DB-backed
upsert logic (SELECT-then-INSERT-or-UPDATE against the `actions` table, with
a fake in-memory table stub) and the `getDbId`/`resolveDbId` lookups it
maintains.

`tests/support/fivem_stubs.lua` stubs the handful of CitizenFX globals these
files reference (`Citizen`, `exports`, `GetResourceState`, `json`, …) so the
source can be loaded under vanilla Lua.

## What is NOT covered (and why)

Anything that only exists inside the CitizenFX runtime cannot be unit tested
here — it needs a live FiveM server (or heavy mocking that wouldn't prove much):

- Net events (`RegisterNetEvent` / `TriggerClientEvent`) and the client↔server flow
- NUI (`SendNUIMessage`, `SetNuiFocus`) and the Vue frontend
- Gameplay natives (`DrawText`, `GetEntityCoords`, keybinds, …)
- Real database I/O through a MySQL connector

For those, test manually against a running server.
