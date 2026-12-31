--- Real MariaDB integration coverage for generated schema and registered
--- migration execution. Run via tests/mariadb_migration_integration.sh.

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
local sourceRoot = assert(os.getenv('OBELISK_MIGRATION_SOURCE_ROOT'), 'OBELISK_MIGRATION_SOURCE_ROOT is required')
local container = assert(os.getenv('OBELISK_TEST_DB_CONTAINER'), 'OBELISK_TEST_DB_CONTAINER is required')
local dbPassword = assert(os.getenv('OBELISK_TEST_DB_PASSWORD'), 'OBELISK_TEST_DB_PASSWORD is required')

dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')
dofile(ROOT .. '/core/server/ORM/Collection.lua')
dofile(ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(ROOT .. '/core/server/ORM/Schema.lua')
dofile(ROOT .. '/core/server/Services/MigrationService.lua')

local currentDatabase = 'mysql'

local function shellQuote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function splitTsv(line)
    local values = {}
    local start = 1
    while true do
        local tab = line:find('\t', start, true)
        if not tab then
            values[#values + 1] = line:sub(start)
            break
        end
        values[#values + 1] = line:sub(start, tab - 1)
        start = tab + 1
    end
    return values
end

local function parseNumber(value)
    if value == nil or value == '\\N' then return nil end
    if value:match('^-?%d+$') then return tonumber(value) end
    if value:match('^-?%d+%.%d+$') then return tonumber(value) end
    return value
end

local function parseResult(output)
    local lines = {}
    for line in output:gmatch('[^\r\n]+') do
        lines[#lines + 1] = line
    end
    if #lines == 0 then return {} end

    local headers = splitTsv(lines[1])
    local rows = {}
    for lineIndex = 2, #lines do
        local values = splitTsv(lines[lineIndex])
        local row = {}
        for columnIndex, header in ipairs(headers) do
            local value = values[columnIndex]
            if header:lower() == 'column_default' and value == 'NULL' then
                value = nil
            elseif not header:lower():match('name$') then
                value = parseNumber(value)
            end
            row[header] = value
            row[columnIndex] = value
        end
        rows[#rows + 1] = row
    end
    return rows
end

local function isReadQuery(sql)
    local verb = sql:match('^%s*([%a]+)')
    return verb and (verb:upper() == 'SELECT' or verb:upper() == 'SHOW' or verb:upper() == 'DESCRIBE')
end

local function executeMariaDB(sql, params)
    local prepared = Database.prepareQuery(sql, params or {})
    local command = 'docker exec -e MYSQL_PWD=' .. shellQuote(dbPassword) .. ' ' ..
        shellQuote(container) .. ' mariadb --batch --raw --column-names -uroot ' ..
        shellQuote(currentDatabase) .. ' --execute ' .. shellQuote(prepared) .. ' 2>&1'
    local process = assert(io.popen(command, 'r'), 'could not start MariaDB client')
    local output = process:read('*a')
    local succeeded, reason, code = process:close()
    if not succeeded then
        error(('MariaDB query failed (%s %s): %s\nSQL: %s'):format(
            tostring(reason), tostring(code), output, prepared), 2)
    end
    if isReadQuery(prepared) then
        return parseResult(output)
    end
    return {affectedRows = 1, insertId = 1}
end

Database.executeQuery = executeMariaDB

local function fail(message)
    error('MariaDB integration: ' .. message, 2)
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        fail((message or 'values differ') .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(actual))
    end
end

local function assertContains(value, needle, message)
    if type(value) ~= 'string' or not value:find(needle, 1, true) then
        fail(message or ('expected "' .. tostring(value) .. '" to contain "' .. needle .. '"'))
    end
end

local function read(path, optional)
    local file = io.open(path, 'r')
    if not file then
        if optional then return nil end
        fail('cannot read ' .. path)
    end
    local contents = file:read('*a')
    file:close()
    return contents
end

local function readRegistry(path, field)
    local decoded = json.decode(read(path))
    if type(decoded) ~= 'table' or type(decoded[field]) ~= 'table' then
        fail('invalid registry ' .. path)
    end
    return decoded[field]
end

local resourceRoots = {}
GetCurrentResourceName = function() return 'obelisk-mariadb-integration' end
LoadResourceFile = function(_, resourcePath)
    for basePath, rootPath in pairs(resourceRoots) do
        if resourcePath:sub(1, #basePath) == basePath then
            return read(rootPath .. '/' .. resourcePath:sub(#basePath + 1), true)
        end
    end
    return nil
end

local function packageRootOverride(name, fallback)
    local environmentName = 'OBELISK_TEST_PACKAGE_ROOT_' .. name:upper():gsub('[^A-Z0-9]', '_')
    return os.getenv(environmentName) or fallback
end

local function makePackage(label, tier, basePath, rootPath, migrations)
    resourceRoots[basePath] = rootPath
    return {
        label = label,
        tier = tier,
        basePath = basePath,
        migrations = migrations,
    }
end

local coreRegistryPath = ROOT .. '/core/server/database/migrations.json'
local coreMigrations = readRegistry(coreRegistryPath, 'migrations')
local allPackages = {
    makePackage('core', 1, 'core/server/database/', ROOT .. '/core/server/database', coreMigrations),
}

local moduleNames = readRegistry(sourceRoot .. '/modules/registry.json', 'modules')
local pluginNames = readRegistry(sourceRoot .. '/plugins/registry.json', 'plugins')
local packagesByLabel = {core = allPackages[1]}

local function addProvisionedPackages(names, tier, group)
    for _, name in ipairs(names) do
        local defaultRoot = sourceRoot .. '/' .. group .. '/' .. name
        local rootPath = packageRootOverride(name, defaultRoot)
        local serverPath = rootPath .. '/server'
        local registryPath = serverPath .. '/migrations.json'
        local migrationNames = {}
        local registrySource = read(registryPath, true)
        if registrySource then
            local decoded = json.decode(registrySource)
            if type(decoded) ~= 'table' or type(decoded.migrations) ~= 'table' then
                fail('invalid package migration registry ' .. registryPath)
            end
            migrationNames = decoded.migrations
        end
        local basePath = group .. '/' .. name .. '/server/'
        local package = makePackage(name, tier, basePath, serverPath, migrationNames)
        packagesByLabel[name] = package
        if #migrationNames > 0 then
            allPackages[#allPackages + 1] = package
        end
    end
end

addProvisionedPackages(moduleNames, 2, 'modules')
addProvisionedPackages(pluginNames, 3, 'plugins')

local function assertPackageFiles(packages)
    for _, package in ipairs(packages) do
        for _, name in ipairs(package.migrations) do
            local path = package.basePath .. 'migrations/' .. name .. '.lua'
            if not LoadResourceFile(GetCurrentResourceName(), path) then
                fail('registered migration file is missing: ' .. path)
            end
        end
    end
end

assertPackageFiles(allPackages)

local function onlyPackages(labels)
    local result = {}
    for _, package in ipairs(allPackages) do
        if labels[package.label] then result[#result + 1] = package end
    end
    for label in pairs(labels) do
        if not packagesByLabel[label] then fail('required package is not provisioned: ' .. label) end
    end
    return result
end

local function onlyMigrations(package, allowedNames)
    local wanted = {}
    for _, name in ipairs(allowedNames) do wanted[name] = true end
    local migrations = {}
    for _, name in ipairs(package.migrations) do
        if wanted[name] then migrations[#migrations + 1] = name end
    end
    for name in pairs(wanted) do
        local found = false
        for _, listed in ipairs(migrations) do
            if listed == name then found = true break end
        end
        if not found then fail('migration is absent from its real package registry: ' .. name) end
    end
    return makePackage(package.label, package.tier, package.basePath,
        resourceRoots[package.basePath], migrations)
end

local function selectDatabase(name)
    currentDatabase = 'mysql'
    Database.execute('CREATE DATABASE IF NOT EXISTS `' .. name .. '`', {})
    currentDatabase = name
end

local function createMigrationLedger()
    Schema.create('migrations', function(table)
        table:id()
        table:string('migration', 255):unique()
        table:integer('batch')
        table:timestamp('created_at')
    end)
end

local function queryCount(sql, params)
    local rows = Database.query(sql, params or {})
    return tonumber(rows[1] and rows[1].count) or 0
end

local function hasColumn(tableName, columnName)
    return queryCount(
        'SELECT COUNT(*) AS count FROM information_schema.COLUMNS ' ..
        'WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?',
        {tableName, columnName}) > 0
end

local function assertColumn(tableName, columnName, expected)
    assertEqual(hasColumn(tableName, columnName), expected,
        tableName .. '.' .. columnName .. ' presence')
end

local function assertForeignKey(tableName, columnName, targetTable, deleteRule)
    local rows = Database.query(
        'SELECT k.CONSTRAINT_NAME AS constraint_name, k.REFERENCED_TABLE_NAME AS referenced_table, ' ..
        'k.REFERENCED_COLUMN_NAME AS referenced_column, r.DELETE_RULE AS delete_rule ' ..
        'FROM information_schema.KEY_COLUMN_USAGE AS k ' ..
        'JOIN information_schema.REFERENTIAL_CONSTRAINTS AS r ' ..
        'ON r.CONSTRAINT_SCHEMA = k.CONSTRAINT_SCHEMA AND r.TABLE_NAME = k.TABLE_NAME ' ..
        'AND r.CONSTRAINT_NAME = k.CONSTRAINT_NAME ' ..
        'WHERE k.CONSTRAINT_SCHEMA = DATABASE() AND k.TABLE_NAME = ? AND k.COLUMN_NAME = ? ' ..
        'AND k.REFERENCED_TABLE_NAME IS NOT NULL', {tableName, columnName})
    assertEqual(#rows, 1, tableName .. '.' .. columnName .. ' FK count')
    assertEqual(rows[1].referenced_table, targetTable, tableName .. '.' .. columnName .. ' target table')
    assertEqual(rows[1].referenced_column, 'id', tableName .. '.' .. columnName .. ' target column')
    assertEqual(rows[1].delete_rule, deleteRule, tableName .. '.' .. columnName .. ' delete rule')
    assert(#rows[1].constraint_name <= 63,
        tableName .. '.' .. columnName .. ' FK name exceeds shared identifier limit')
end

local function assertDepartmentPairUniqueIndex()
    local rows = Database.query(
        'SELECT INDEX_NAME AS index_name, NON_UNIQUE AS non_unique, ' ..
        'SEQ_IN_INDEX AS sequence, COLUMN_NAME AS column_name ' ..
        'FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() ' ..
        'AND TABLE_NAME = ? ORDER BY INDEX_NAME, SEQ_IN_INDEX',
        {'organization_department_members'})
    local indexes = {}
    for _, row in ipairs(rows) do
        local name = row.index_name
        assert(#name <= 63, 'index name exceeds shared identifier limit: ' .. name)
        indexes[name] = indexes[name] or {unique = tonumber(row.non_unique) == 0, columns = {}}
        indexes[name].columns[#indexes[name].columns + 1] = row.column_name
    end
    local found = false
    for _, index in pairs(indexes) do
        if index.unique and #index.columns == 2 and
           index.columns[1] == 'membership_id' and index.columns[2] == 'department_id' then
            found = true
        end
    end
    assert(found, 'organization_department_members lacks the expected unique pair index')
end

local function migrationMarkerCount(name)
    return queryCount('SELECT COUNT(*) AS count FROM migrations WHERE migration = ?', {name})
end

local function packageMigrationCount(packages)
    local count = 0
    for _, package in ipairs(packages) do count = count + #package.migrations end
    return count
end

local function run(packages, description)
    local ok, detail = MigrationService.runPackages(packages)
    if not ok then fail((description or 'migration run') .. ' failed: ' .. tostring(detail)) end
end

local function testFullFreshAndRepeat()
    selectDatabase('obelisk_migrations_fresh')
    createMigrationLedger()
    run(allPackages, 'full fresh package migration')
    local markerCount = queryCount('SELECT COUNT(*) AS count FROM migrations')
    assertEqual(markerCount, packageMigrationCount(allPackages), 'fresh migration marker count')

    assertColumn('actions', 'name', true)
    assertColumn('actions', 'action_id', false)
    assertColumn('policies', 'name', true)
    assertColumn('policies', 'policy_id', false)
    assertColumn('interactions', 'owner_type', true)
    assertColumn('interactions', 'owner_id', true)
    assertColumn('cardealer_shops', 'interaction_id', false)
    assertColumn('cardealer_shops', 'garage_id', true)
    assertColumn('shop_stock', 'max_qty', true)
    assertColumn('shop_stock', 'restock_amount', true)
    assertColumn('shop_stock', 'last_restocked_at', true)

    assertForeignKey('cardealer_shops', 'garage_id', 'garages', 'SET NULL')
    assertForeignKey('cardealer_listings', 'dealer_shop_id', 'cardealer_shops', 'CASCADE')
    assertForeignKey('cardealer_listings', 'base_vehicle_id', 'base_vehicles', 'CASCADE')
    assertDepartmentPairUniqueIndex()

    run(allPackages, 'repeat package migration')
    assertEqual(queryCount('SELECT COUNT(*) AS count FROM migrations'), markerCount,
        'repeat run changed the migration ledger count')
end

local function testMissingGarageStopsAndRetries()
    selectDatabase('obelisk_migrations_missing_garage')
    createMigrationLedger()
    local names = {
        core = true,
        oblsk_organizations = true,
        oblsk_vehicles = true,
        oblsk_cardealer = true,
    }
    local packages = onlyPackages(names)
    local ok, detail = MigrationService.runPackages(packages)
    assertEqual(ok, false, 'dealer migration must fail before its garage dependency exists')
    assertContains(detail, '2026_08_15_133000_create_cardealer_shops_table',
        'failure should identify the dealer migration')
    assertContains(detail, 'ERROR', 'failure should include the database error')
    assertEqual(migrationMarkerCount('2026_08_15_133000_create_cardealer_shops_table'), 0,
        'failed dealer migration was marked complete')
    assertEqual(Schema.hasTable('cardealer_shops'), false,
        'failed CREATE TABLE left an unexpected dealer table')

    packages[#packages + 1] = assert(packagesByLabel.oblsk_garage,
        'garage package must be locally provisioned')
    run(packages, 'dealer retry after adding garage dependency')
    assertEqual(migrationMarkerCount('2026_08_15_133000_create_cardealer_shops_table'), 1,
        'successful dealer retry did not persist exactly one marker')
    assertColumn('cardealer_shops', 'garage_id', true)
end

local function testRestockBackfillAndRepeat()
    selectDatabase('obelisk_migrations_shop_backfill')
    createMigrationLedger()
    local core = onlyMigrations(packagesByLabel.core, {
        '2024_10_04_000002_create_interactions_table',
    })
    local items = onlyMigrations(assert(packagesByLabel.oblsk_items), {
        '2026_08_10_041853_create_base_items_table',
    })
    local shop = packagesByLabel.oblsk_shop
    local shopTables = onlyMigrations(assert(shop), {
        '2026_08_12_140000_create_shops_table',
        '2026_08_12_140001_create_shop_stock_table',
    })
    run({core, items, shopTables}, 'shop base tables')

    Database.execute([[
        INSERT INTO interactions (id, x, y, z, label, action_id, enabled)
        VALUES (1, 1, 2, 3, 'Integration shop', 'shop:integration', 1)
    ]], {})
    Database.execute("INSERT INTO shops (id, name, interaction_id) VALUES (1, 'Integration shop', 1)", {})
    Database.execute("INSERT INTO base_items (id, name) VALUES (1, 'integration-low'), (2, 'integration-high')", {})
    Database.execute([[
        INSERT INTO shop_stock (id, shop_id, base_item_id, price, qty)
        VALUES (1, 1, 1, 2.50, 4), (2, 1, 2, 3.50, 15)
    ]], {})

    local restock = onlyMigrations(shop, {
        '2026_08_16_040000_add_restock_columns_to_shop_stock_table',
    })
    run({restock}, 'shop restock migration')
    local rows = Database.query(
        'SELECT id, qty, max_qty, restock_amount FROM shop_stock ORDER BY id', {})
    assertEqual(#rows, 2, 'restock backfill row count')
    assertEqual(rows[1].max_qty, 10, 'restock backfill did not use default amount for low stock')
    assertEqual(rows[2].max_qty, 15, 'restock backfill did not preserve higher existing quantity')
    assertEqual(rows[1].restock_amount, 10, 'restock default was not applied')

    run({restock}, 'repeat shop restock migration')
    rows = Database.query('SELECT id, qty, max_qty, restock_amount FROM shop_stock ORDER BY id', {})
    assertEqual(rows[1].max_qty, 10, 'repeat shop run changed the first cap')
    assertEqual(rows[2].max_qty, 15, 'repeat shop run changed the second cap')
end

local function testDealerOwnerBackfill()
    selectDatabase('obelisk_migrations_dealer_owner')
    createMigrationLedger()
    local core = onlyMigrations(packagesByLabel.core, {
        '2024_10_04_000002_create_interactions_table',
        '2026_08_17_180000_add_owner_to_interactions_table',
    })
    local organizations = assert(packagesByLabel.oblsk_organizations)
    local vehicles = assert(packagesByLabel.oblsk_vehicles)
    local garage = assert(packagesByLabel.oblsk_garage)
    local dealer = onlyMigrations(assert(packagesByLabel.oblsk_cardealer), {
        '2026_08_15_133000_create_cardealer_shops_table',
        '2026_08_15_133001_create_cardealer_listings_table',
        '2026_08_15_220200_add_organization_id_to_cardealer_shops_table',
    })
    run({core, organizations, vehicles, garage, dealer}, 'dealer pre-backfill migrations')

    Database.execute([[
        INSERT INTO interactions (id, x, y, z, label, action_id, enabled)
        VALUES (1, 10, 20, 30, 'Dealer interaction', 'dealer:open', 1)
    ]], {})
    Database.execute("INSERT INTO cardealer_shops (id, name, interaction_id) VALUES (1, 'Dealer', 1)", {})
    run({onlyMigrations(assert(packagesByLabel.oblsk_cardealer), {
        '2026_08_17_180007_drop_interaction_id_from_cardealer_shops_table',
    })}, 'dealer owner backfill/drop migration')

    assertColumn('cardealer_shops', 'interaction_id', false)
    local ownerRows = Database.query(
        "SELECT owner_type, owner_id FROM interactions WHERE id = ?", {1})
    assertEqual(#ownerRows, 1, 'dealer interaction owner row count')
    assertEqual(ownerRows[1].owner_type, 'CarDealerShop', 'dealer owner type was not backfilled')
    assertEqual(ownerRows[1].owner_id, 1, 'dealer owner id was not backfilled')
    assertEqual(queryCount('SELECT COUNT(*) AS count FROM cardealer_shops'), 1,
        'dealer row was not preserved during backfill')
end

local function testLegacyForeignKeyDropOrder()
    selectDatabase('obelisk_migrations_fresh')
    Schema.create('integration_fk_parent', function(table)
        table:id()
    end)
    Database.execute([[
        CREATE TABLE integration_fk_legacy (
            id INT NOT NULL AUTO_INCREMENT,
            parent_id INT NOT NULL,
            PRIMARY KEY (id),
            UNIQUE KEY integration_fk_legacy_parent_id_unique (parent_id),
            FOREIGN KEY (parent_id) REFERENCES integration_fk_parent(id)
        ) ENGINE=InnoDB
    ]], {})

    local before = Database.query(
        'SELECT CONSTRAINT_NAME AS constraint_name FROM information_schema.KEY_COLUMN_USAGE ' ..
        'WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ? ' ..
        'AND REFERENCED_TABLE_NAME IS NOT NULL', {'integration_fk_legacy', 'parent_id'})
    assertEqual(#before, 1, 'legacy FK should exist before drop')
    assertEqual(type(before[1].constraint_name), 'string',
        'test table should receive a string server-generated FK name')
    assert(before[1].constraint_name ~= '', 'server-generated FK name must not be empty')
    assert(before[1].constraint_name ~= 'integration_fk_legacy_parent_id_foreign',
        'test table unexpectedly used the framework-generated FK name')

    local ddlOrder = {}
    local originalExecute = Database.executeQuery
    Database.executeQuery = function(sql, params)
        if sql:find('^%s*ALTER TABLE') then ddlOrder[#ddlOrder + 1] = sql end
        return originalExecute(sql, params)
    end
    local ok, err = pcall(function()
        Schema.dropForeignId('integration_fk_legacy', 'parent_id')
    end)
    Database.executeQuery = originalExecute
    if not ok then fail('legacy FK drop failed: ' .. tostring(err)) end

    local foreignIndex, uniqueIndex, columnIndex
    for index, sql in ipairs(ddlOrder) do
        if sql:find('DROP FOREIGN KEY', 1, true) then foreignIndex = index end
        if sql:find('DROP INDEX', 1, true) then uniqueIndex = index end
        if sql:find('DROP COLUMN', 1, true) then columnIndex = index end
    end
    assert(foreignIndex and uniqueIndex and columnIndex,
        'dropForeignId did not issue FK, unique index, and column drops')
    assert(foreignIndex < uniqueIndex and uniqueIndex < columnIndex,
        'dropForeignId did not drop the FK before the unique index and column')
    assertColumn('integration_fk_legacy', 'parent_id', false)
    assertEqual(queryCount(
        'SELECT COUNT(*) AS count FROM information_schema.KEY_COLUMN_USAGE ' ..
        'WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ? ' ..
        'AND REFERENCED_TABLE_NAME IS NOT NULL', {'integration_fk_legacy', 'parent_id'}),
        0, 'server-generated FK remained after drop')
    assertEqual(queryCount(
        'SELECT COUNT(*) AS count FROM information_schema.STATISTICS ' ..
        'WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND INDEX_NAME = ?',
        {'integration_fk_legacy', 'integration_fk_legacy_parent_id_unique'}),
        0, 'convention unique index remained after drop')
end

local function testCharacterHealthTimestampColumnContracts()
    selectDatabase('obelisk_migrations_character_health_contract')
    createMigrationLedger()
    local characters = onlyMigrations(assert(packagesByLabel.oblsk_characters), {
        '2026_08_17_010000_create_player_injuries_table',
        '2026_08_17_010001_create_player_illnesses_table',
        '2026_08_17_010002_create_player_states_table',
    })
    run({characters}, 'character health timestamp column contracts')

    assertEqual(Schema.assertColumnDefinition('player_injuries', 'created_at', 'timestamp', {}, false), true,
        'injury created_at timestamp contract failed')
    assertEqual(Schema.assertColumnDefinition('player_injuries', 'treated_at', 'timestamp', {}, true), true,
        'injury treated_at timestamp contract failed')
    assertEqual(Schema.assertColumnDefinition('player_illnesses', 'onset_at', 'timestamp', {}, false), true,
        'illness onset_at timestamp contract failed')
    assertEqual(Schema.assertColumnDefinition('player_illnesses', 'treated_at', 'timestamp', {}, true), true,
        'illness treated_at timestamp contract failed')
    assertEqual(Schema.assertColumnDefinition('player_states', 'state_since', 'timestamp', {}, false), true,
        'player state state_since timestamp contract failed')
    assertEqual(Schema.assertColumnDefinition('player_states', 'updated_at', 'timestamp', {}, false), true,
        'player state updated_at timestamp contract failed')
end

local testCases = {
    {name = 'fresh_and_repeat', run = testFullFreshAndRepeat},
    {name = 'missing_garage_retry', run = testMissingGarageStopsAndRetries},
    {name = 'restock_backfill', run = testRestockBackfillAndRepeat},
    {name = 'dealer_owner_backfill', run = testDealerOwnerBackfill},
    {name = 'legacy_fk_drop_order', run = testLegacyForeignKeyDropOrder},
    {name = 'character_health_timestamp_contract', run = testCharacterHealthTimestampColumnContracts},
}
local selectedCases = {}
local selection = os.getenv('OBELISK_TEST_MARIADB_CASES') or ''
for name in selection:gmatch('[^,]+') do selectedCases[name] = true end
local ranCases = 0
for _, testCase in ipairs(testCases) do
    if next(selectedCases) == nil or selectedCases[testCase.name] then
        testCase.run()
        ranCases = ranCases + 1
    end
end
for name in pairs(selectedCases) do
    local found = false
    for _, testCase in ipairs(testCases) do
        if testCase.name == name then found = true break end
    end
    if not found then fail('unknown test case selection: ' .. name) end
end

print('MariaDB migration integration checks passed (' .. tostring(ranCases) .. ' cases; ' ..
    tostring(#allPackages) .. ' registered packages, ' ..
    tostring(packageMigrationCount(allPackages)) .. ' migrations in source registries)')
