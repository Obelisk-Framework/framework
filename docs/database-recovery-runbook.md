# MariaDB migration recovery runbook

This runbook covers a database that may have stopped partway through migrations or may have migration rows that claim success while the matching DDL is incomplete. It is a planning and audit procedure. The SQL in [`mariadb-migration-audit.sql`](mariadb-migration-audit.sql) is read-only.

## Scope and evidence

The affected installation has no confirmed current database copy or pre-deployment dump available to this recovery. No live database or server was inspected while preparing this runbook, so the current ledger and schema state are unknown. Treat the reported failures as hypotheses until the audit output confirms them.

The relevant migration families are:

- `oblsk_organizations`: `2026_08_11_080000_create_organizations_table` through `2026_08_11_080004_create_organization_department_members_table`.
- Core: `2026_08_17_180000_add_owner_to_interactions_table`.
- `oblsk_cardealer`: `2026_08_15_133000_create_cardealer_shops_table`, `2026_08_15_133001_create_cardealer_listings_table`, `2026_08_15_220200_add_organization_id_to_cardealer_shops_table`, and `2026_08_17_180007_drop_interaction_id_from_cardealer_shops_table`.
- `oblsk_shop`: `2026_08_16_040000_add_restock_columns_to_shop_stock_table`.

Use the exact deployed artifact's migration registries when comparing names. A local checkout or a migration ledger alone does not establish which migration code ran on the server.

The pre-fix source snapshot inspected for this runbook had migration files omitted from `core/server/database/migrations.json`: `2026_08_17_000000_create_weather_forecast_table`, `2026_08_17_010000_create_player_injuries_table`, `2026_08_17_010001_create_player_illnesses_table`, `2026_08_17_010002_create_player_states_table`, `2026_08_17_180000_add_owner_to_interactions_table`, `2026_08_21_140500_rename_actions_action_id_to_name`, and `2026_08_21_140501_rename_policies_policy_id_to_name`. The implementation in this change registers these files. The pre-fix `plugins/registry.json` listed `oblsk_cardealer` before `oblsk_garage`, while `cardealer_shops` has an FK to `garages`; the implementation now schedules garage migrations before dealer migrations. These are baseline findings, not a description of the repaired artifact. Verify the deployed artifact's registries when auditing a real database. A file existing in the checkout does not prove it was registered or run.

## 1. Freeze writes and capture read-only evidence

1. Keep the FiveM resource stopped so startup cannot run or retry migrations while the audit is in progress. Do not restart it to “see what happens.”
2. Connect to the intended database using a read-only MariaDB account. Confirm the selected database and server version before querying. Do not run the script against a similarly named schema by accident.
3. Run the SQL file in order, one statement at a time. First inspect the table-presence output; skip a ledger or row-level query if one of its required tables or columns is absent. Do not paste the whole file into a client that will blindly run every statement after an error.
4. Save the complete applicable output of `mariadb-migration-audit.sql`, the deployed resource version/commit, and the migration error logs together. Protect the output as operational data.
5. If `migrations` is missing or any expected table or column is absent, record that fact. Do not create the ledger/table to make the audit pass.

Because no current database copy is available, stop after the read-only audit. Before any repair is attempted, obtain and verify a current backup from the database owner. Restore it into an isolated MariaDB instance matching the production version and character set, then rehearse the repair there. Do not use a pre-deployment dump as a substitute for the missing current copy; it cannot contain writes made since that dump.

## 2. Compare the ledger with the live schema

The `migrations` table is a record of names that a runner recorded; it is not proof that all DDL or data changes are present. MariaDB DDL often commits independently of surrounding application code, so a migration can leave partial state. A prior runner that recorded completion after an error makes the ledger even less authoritative.

Classify each migration using both the ledger output and `information_schema` output:

| Ledger row | Actual structure | Handling |
| --- | --- | --- |
| absent | absent | Pending only after confirming this is the deployed migration registry and dependencies are ready. |
| absent | complete | Possible interruption after DDL and before ledger insert. Do not replay; verify data effects and identify an explicit reconciliation path. |
| absent | partial | Interrupted migration. Do not replay blindly; plan an idempotent forward repair against the exact observed shape. |
| present | complete | Verify data effects and application expectations before considering it healthy. |
| present | absent or partial | Treat as a false-success ledger entry. Do not delete the ledger row or rerun the old migration. Build and rehearse a forward repair that recognizes the observed state. |

Never “fix” a mismatch by deleting rows from `migrations`, renaming migration files, setting a row manually, or running all migrations again. Preserve the original ledger as evidence. Any repair should be a new, reviewed, forward-only migration or a narrowly scoped DBA change documented against the captured schema. It must inspect current columns, indexes, and constraints before each operation and tolerate already-completed steps without hiding unrelated errors.

## 3. Organization department-members index

The migration creates `organization_department_members` with `membership_id`, `department_id`, and a unique pair index. The generated name `organization_department_members_membership_id_department_id_unique` is 66 characters, beyond MariaDB's 64-character identifier limit. A create migration may have failed before the table existed, or an older/partial table may exist with some of the expected objects. Inspect the actual table and index rows; do not infer state from the error or ledger.

Before adding a shorter unique index, confirm that the table exists, both columns have the expected integer types, the intended unique pair is not already enforced under another name, and the duplicate-pair query in the SQL file returns no rows. Review orphan and cross-organization assignment rows as well. This migration does not itself declare foreign keys, so an index fix alone does not establish that memberships and departments refer to valid rows in the same organization. Do not delete duplicate or orphan rows automatically; determine ownership and intended assignments first.

## 4. Dealer foreign keys and polymorphic interaction ownership

The dealer migrations intend these relationships:

| Child column | Target | Delete behavior |
| --- | --- | --- |
| `cardealer_shops.interaction_id` | `interactions.id` | `CASCADE` |
| `cardealer_shops.garage_id` | `garages.id` | `SET NULL` |
| `cardealer_listings.dealer_shop_id` | `cardealer_shops.id` | `CASCADE` |
| `cardealer_listings.base_vehicle_id` | `base_vehicles.id` | `CASCADE` |

These are source intentions, not proof of the deployed constraint definitions. Compare the column types and signedness, referenced table/column, actions, and actual constraint names using the audit output. The current schema builder emits `id()` as `INT` and `foreignId()` as `INT`; a deployed revision may differ. Check `COLUMN_TYPE` for both sides before any FK change. Run the orphan queries only when the referenced tables and columns exist. Orphan listings and shops can represent live stock or delivery configuration; never drop/recreate tables to clear a constraint error.

The later dealer migration copies the old `cardealer_shops.interaction_id` relationship into `interactions.owner_type = 'CarDealerShop'` and `owner_id = cardealer_shops.id`, then removes the old column and its objects. `interactions.owner_type` is polymorphic text, not a closed enum; valid values depend on the loaded model classes. Review the grouped values rather than classifying every unfamiliar value as invalid.

In the pre-fix baseline, the core registry omitted `2026_08_17_180000_add_owner_to_interactions_table` and the actions/policies rename migrations; the implementation now registers them. For an affected deployed database, check the exact artifact and live `interactions` columns before attributing an unknown-column error to failed DDL. If the application expects `actions.name` or `policies.name`, inspect whether the old `action_id`/`policy_id` columns or renamed columns are present and compare both rename entries with the ledger. A prior partial rename or false-success ledger row needs an observed-state forward repair.

In the pre-fix plugin order, `oblsk_cardealer` preceded `oblsk_garage`; the implementation now schedules garage migrations first. Since the dealer create migration references `garages`, the old order could reach that FK before its target table existed. Check the deployed order, garage migration ledger row, and `garages` table; an absent target table points to a migration-order dependency and does not establish a malformed column definition. Rehearse the deployed repair on the backup clone.

If the backfill reports an unknown `owner_type` column, first compare the core `add_owner_to_interactions_table` ledger row with the live `interactions` columns. Do not add the column or rerun the dealer migration ad hoc. If the column exists, use the collision query before any backfill: an existing nonmatching owner may belong to another model and must not be overwritten without investigation. Confirm every old shop-to-interaction mapping has exactly one corresponding owner row before removing `interaction_id`.

If `cardealer_shops.interaction_id` has already been removed while matching `CarDealerShop` owner rows are missing, the current tables no longer contain the old mapping. Do not guess or recreate links from row order. Recover the mapping only from an authoritative backup or other verified source; otherwise record the unresolved rows and keep the repair blocked until an owner makes a data decision.

When a constraint or index drop is needed, obtain its real name from `information_schema`; server-generated names can differ from the name expected by an old migration. On MariaDB, drop an FK before dropping an index it depends on. Do not issue a guessed `DROP INDEX` or `DROP FOREIGN KEY`. The recovery SQL intentionally contains no DDL.

## 5. Shop restock columns and `getSync` failure

The restock migration adds `max_qty`, `restock_amount`, and `last_restocked_at`, then reads existing `shop_stock` rows to initialize `max_qty` from the larger of current quantity and restock amount. A runtime failure such as `getSync` being nil indicates an API/runtime mismatch; it does not show whether the preceding `ALTER TABLE` statements took effect. Inspect all three columns and their defaults/nullability, then review the data audit output.

`max_qty` is nullable in the migration, so nulls are useful evidence but not enough to infer a safe value. Existing stock may have changed since the migration attempt, and administrators may have changed caps after a successful run. Rows where `max_qty < qty`, `restock_amount` is null, or values are otherwise unusual are review candidates, not automatic repairs. Do not blanket-update them or replay the old migration. A forward repair must handle columns that are missing, already present, or only partly added, and must preserve current quantities and operator-configured values.

## 6. Rehearse and validate a forward repair

Once a current backup exists, use a clone of that backup and the exact deployed application artifact. Before making changes, capture table row counts, relevant columns, all indexes and foreign keys, duplicate/orphan query output, owner-mapping collisions, and restock values. Preserve these results with the repair record.

The proposed repair must:

- Be additive or narrowly corrective, based on the observed schema, and avoid table drops, broad data replacement, or blanket migration-ledger edits.
- Preserve organization assignments, dealer listings, shop-to-interaction relationships, interaction owners, shop stock quantities, and configured restock values.
- Check data preconditions before adding unique constraints or foreign keys. Resolve any duplicate, orphan, or owner collision only with an explicit data decision.
- Treat each DDL and data step as independently committed. If a step fails, report the migration and database error, leave its ledger row unrecorded, and make the next run safe against steps already applied.
- Write the migration ledger row only after all intended structure and data checks pass. A failure must not print completion or be marked successful.

After rehearsal, rerun the read-only audit against the repaired clone and compare it with the captured baseline. Confirm the expected objects and rules, no new duplicate/orphan rows, one-to-one dealer interaction ownership, unchanged row counts where no data migration is intended, and preserved shop quantities and operator values. Then verify fresh-install, upgrade-from-this-observed-shape, and repeat-run behavior on disposable databases; force one migration failure and confirm it is reported and not recorded as complete. Only after those checks should the database owner schedule a backed-up production repair window.
