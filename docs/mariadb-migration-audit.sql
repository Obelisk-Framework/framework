-- Read-only audit for the migration recovery runbook.
-- Run with a MariaDB account that has SELECT/metadata access only, connected
-- to the intended application database. This file contains no DDL or DML.
-- Run this file in order, one statement at a time. Check the table/column
-- inventory first; skip any later statement whose required objects are absent.
-- Do not hand the whole file to a client that blindly continues after errors.

SELECT DATABASE() AS selected_database, VERSION() AS server_version;

START TRANSACTION READ ONLY;

-- Run this inventory before any query against a listed application table.
-- A missing row means the table is absent in the selected database (or the
-- selected database is wrong).
SELECT TABLE_NAME, TABLE_TYPE, ENGINE, TABLE_COLLATION
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
      'migrations',
      'actions', 'policies',
      'organizations', 'departments', 'ranks', 'organization_memberships',
      'organization_department_members',
      'interactions', 'garages', 'base_vehicles',
      'cardealer_shops', 'cardealer_listings',
      'shops', 'shop_stock'
  )
ORDER BY TABLE_NAME;

-- Ledger history. Keep the full result, not only the listed troubled rows.
-- Run these two statements only if the inventory above includes `migrations`.
SELECT migration, batch, created_at
FROM migrations
ORDER BY batch, migration;

SELECT migration, batch, created_at
FROM migrations
WHERE migration IN (
    '2026_08_11_080000_create_organizations_table',
    '2026_08_11_080001_create_departments_table',
    '2026_08_11_080002_create_ranks_table',
    '2026_08_11_080003_create_organization_memberships_table',
    '2026_08_11_080004_create_organization_department_members_table',
    '2026_08_17_000000_create_weather_forecast_table',
    '2026_08_17_010000_create_player_injuries_table',
    '2026_08_17_010001_create_player_illnesses_table',
    '2026_08_17_010002_create_player_states_table',
    '2026_08_17_180000_add_owner_to_interactions_table',
    '2026_08_21_140500_rename_actions_action_id_to_name',
    '2026_08_21_140501_rename_policies_policy_id_to_name',
    '2026_08_12_060000_create_garages_table',
    '2026_08_15_133000_create_cardealer_shops_table',
    '2026_08_15_133001_create_cardealer_listings_table',
    '2026_08_15_220200_add_organization_id_to_cardealer_shops_table',
    '2026_08_17_180007_drop_interaction_id_from_cardealer_shops_table',
    '2026_08_16_040000_add_restock_columns_to_shop_stock_table'
)
ORDER BY migration;

-- Actual columns and types. COLUMN_TYPE shows signedness (for example,
-- "int" versus "int unsigned") needed when checking FK compatibility.
SELECT TABLE_NAME, ORDINAL_POSITION, COLUMN_NAME, COLUMN_TYPE,
       IS_NULLABLE, COLUMN_DEFAULT, EXTRA
FROM information_schema.COLUMNS
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
      'migrations',
      'actions', 'policies',
      'organizations', 'departments', 'ranks', 'organization_memberships',
      'organization_department_members',
      'interactions', 'garages', 'base_vehicles',
      'cardealer_shops', 'cardealer_listings',
      'shops', 'shop_stock'
  )
ORDER BY TABLE_NAME, ORDINAL_POSITION;

-- Actual index names, ordered columns, uniqueness, and prefix lengths.
SELECT TABLE_NAME, INDEX_NAME, NON_UNIQUE, SEQ_IN_INDEX, COLUMN_NAME,
       SUB_PART, INDEX_TYPE
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
      'organization_department_members',
      'organization_memberships', 'actions', 'policies',
      'interactions', 'cardealer_shops', 'cardealer_listings',
      'shop_stock'
  )
ORDER BY TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX;

-- Actual FK names, targets, and delete/update rules. Names are deliberately
-- discovered here instead of assumed from migration source.
SELECT k.TABLE_NAME, k.CONSTRAINT_NAME, k.COLUMN_NAME,
       k.REFERENCED_TABLE_NAME, k.REFERENCED_COLUMN_NAME,
       r.UPDATE_RULE, r.DELETE_RULE
FROM information_schema.KEY_COLUMN_USAGE AS k
LEFT JOIN information_schema.REFERENTIAL_CONSTRAINTS AS r
  ON r.CONSTRAINT_SCHEMA = k.CONSTRAINT_SCHEMA
 AND r.TABLE_NAME = k.TABLE_NAME
 AND r.CONSTRAINT_NAME = k.CONSTRAINT_NAME
WHERE k.CONSTRAINT_SCHEMA = DATABASE()
  AND k.REFERENCED_TABLE_NAME IS NOT NULL
  AND k.TABLE_NAME IN (
      'departments', 'ranks', 'organization_memberships',
      'organization_department_members',
      'cardealer_shops', 'cardealer_listings', 'shop_stock'
  )
ORDER BY k.TABLE_NAME, k.CONSTRAINT_NAME, k.ORDINAL_POSITION;

-- The generated organization department membership unique-index name is
-- 66 characters. MariaDB index identifiers are limited to 64 characters.
SELECT CHAR_LENGTH(
    'organization_department_members_membership_id_department_id_unique'
) AS generated_index_name_chars,
64 AS mariadb_identifier_limit;

-- The following data checks assume information_schema confirmed every listed
-- table and column. If not, skip the affected statement and record why.

-- Duplicate organization department assignments. Required to be empty before
-- adding a unique key on (membership_id, department_id).
SELECT membership_id, department_id, COUNT(*) AS duplicate_rows
FROM organization_department_members
GROUP BY membership_id, department_id
HAVING COUNT(*) > 1
ORDER BY membership_id, department_id;

-- Missing membership/department parents or assignments crossing organizations.
SELECT odm.id, odm.membership_id, odm.department_id,
       om.organization_id AS membership_organization_id,
       d.organization_id AS department_organization_id,
       CASE
           WHEN om.id IS NULL THEN 'missing_membership'
           WHEN d.id IS NULL THEN 'missing_department'
           WHEN om.organization_id <> d.organization_id THEN 'different_organizations'
       END AS issue
FROM organization_department_members AS odm
LEFT JOIN organization_memberships AS om ON om.id = odm.membership_id
LEFT JOIN departments AS d ON d.id = odm.department_id
WHERE om.id IS NULL
   OR d.id IS NULL
   OR om.organization_id <> d.organization_id
ORDER BY odm.id
LIMIT 500;

-- Dealer child rows with missing parents. Run each statement only when both
-- sides and the listed columns exist.
SELECT l.id, l.dealer_shop_id
FROM cardealer_listings AS l
LEFT JOIN cardealer_shops AS s ON s.id = l.dealer_shop_id
WHERE l.dealer_shop_id IS NOT NULL AND s.id IS NULL
ORDER BY l.id
LIMIT 500;

SELECT l.id, l.base_vehicle_id
FROM cardealer_listings AS l
LEFT JOIN base_vehicles AS v ON v.id = l.base_vehicle_id
WHERE l.base_vehicle_id IS NOT NULL AND v.id IS NULL
ORDER BY l.id
LIMIT 500;

SELECT s.id, s.garage_id
FROM cardealer_shops AS s
LEFT JOIN garages AS g ON g.id = s.garage_id
WHERE s.garage_id IS NOT NULL AND g.id IS NULL
ORDER BY s.id
LIMIT 500;

-- Old interaction link checks. Skip if cardealer_shops.interaction_id is gone.
SELECT s.interaction_id, COUNT(*) AS shop_rows
FROM cardealer_shops AS s
WHERE s.interaction_id IS NOT NULL
GROUP BY s.interaction_id
HAVING COUNT(*) > 1
ORDER BY s.interaction_id;

SELECT s.id AS shop_id
FROM cardealer_shops AS s
WHERE s.interaction_id IS NULL
ORDER BY s.id
LIMIT 500;

SELECT s.id AS shop_id, s.interaction_id
FROM cardealer_shops AS s
LEFT JOIN interactions AS i ON i.id = s.interaction_id
WHERE s.interaction_id IS NOT NULL AND i.id IS NULL
ORDER BY s.id
LIMIT 500;

-- Polymorphic owner values are open-ended. Use the counts for review against
-- model classes in the exact deployed artifact; unfamiliar values alone are
-- not proof of bad data.
SELECT owner_type, COUNT(*) AS interaction_rows
FROM interactions
GROUP BY owner_type
ORDER BY owner_type;

-- Stale CarDealerShop owner references after a backfill/drop.
SELECT i.id AS interaction_id, i.owner_id
FROM interactions AS i
LEFT JOIN cardealer_shops AS s ON s.id = i.owner_id
WHERE i.owner_type = 'CarDealerShop'
  AND i.owner_id IS NOT NULL
  AND s.id IS NULL
ORDER BY i.id
LIMIT 500;

-- Existing owner values that a shop-to-interaction backfill would overwrite.
-- Skip if either owner column or the old shop interaction_id column is absent.
SELECT s.id AS shop_id, s.interaction_id,
       i.owner_type AS current_owner_type, i.owner_id AS current_owner_id
FROM cardealer_shops AS s
JOIN interactions AS i ON i.id = s.interaction_id
WHERE (i.owner_type IS NULL AND i.owner_id IS NOT NULL)
   OR (i.owner_type IS NOT NULL
       AND (i.owner_type <> 'CarDealerShop' OR i.owner_id <> s.id OR i.owner_id IS NULL))
ORDER BY s.id
LIMIT 500;

-- Restock values. Requires all four columns to exist. Values are review
-- candidates; this query does not declare them safe to rewrite.
SELECT COUNT(*) AS stock_rows,
       SUM(qty IS NULL) AS null_qty_rows,
       SUM(max_qty IS NULL) AS null_max_qty_rows,
       SUM(restock_amount IS NULL) AS null_restock_amount_rows,
       SUM(last_restocked_at IS NULL) AS null_last_restocked_at_rows,
       SUM(max_qty < qty) AS max_below_current_qty_rows
FROM shop_stock;

SELECT id, shop_id, base_item_id, qty, max_qty,
       restock_amount, last_restocked_at
FROM shop_stock
WHERE qty IS NULL
   OR max_qty IS NULL
   OR restock_amount IS NULL
   OR (max_qty < qty)
ORDER BY id
LIMIT 500;

COMMIT;
