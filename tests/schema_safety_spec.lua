--- Regression coverage for generated identifiers, sync API compatibility,
--- named foreign keys, and safe foreignId removal order.
--- Run from the repository root: lua5.4 tests/schema_safety_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')
dofile(ROOT .. '/core/server/ORM/Collection.lua')
dofile(ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(ROOT .. '/core/server/ORM/Schema.lua')

local function assertContains(value, needle, message)
    assert(value:find(needle, 1, true), message or ('missing ' .. needle .. ' in ' .. value))
end

local function indexOf(values, predicate)
    for index, value in ipairs(values) do
        if predicate(value) then return index end
    end
end

local memberships = Schema.Blueprint.new('organization_department_members')
memberships:unique({'membership_id', 'department_id'})
local membershipIndex = memberships.indexes[1].name
assert(#membershipIndex <= 63, 'default composite unique index exceeds DB identifier limit: ' .. membershipIndex)

local dealer = Schema.Blueprint.new('cardealer_shops')
dealer:id()
dealer:foreignId('interaction_id'):constrained('interactions'):onDelete('CASCADE')
local dealerSql = dealer:toSql()[1]
assertContains(dealerSql,
    'CONSTRAINT `cardealer_shops_interaction_id_foreign` FOREIGN KEY',
    'CREATE TABLE must name a foreign key so a later migration can drop it by convention')

local query = QueryBuilder.new('shop_stock')
local originalQuery = Database.query
local expectedRows = {{id = 8, qty = 3, restock_amount = 10}}
Database.query = function(sql, params)
    if sql:find('SELECT * FROM `shop_stock`', 1, true) then
        return expectedRows
    end
    error('unexpected query: ' .. tostring(sql))
end
assert(query.getSync, 'legacy plugin migration API QueryBuilder:getSync is missing')
local rows = query:getSync()
assert(rows == expectedRows, 'getSync must forward to the synchronous get implementation')
Database.query = originalQuery

local trace = {}
Database.query = function(sql, params)
    trace[#trace + 1] = {sql = sql, params = params}
    if sql:find('KEY_COLUMN_USAGE', 1, true) then
        return {{CONSTRAINT_NAME = 'legacy_table_ibfk_1'}}
    elseif sql:find('STATISTICS', 1, true) then
        return {{INDEX_NAME = 'legacy_table_parent_id_unique', NON_UNIQUE = 0}}
    elseif sql:find('COLUMNS', 1, true) then
        return {{count = 1}}
    end
    return {}
end

Schema.dropForeignId('legacy_table', 'parent_id')

local foreignIndex = indexOf(trace, function(entry)
    return entry.sql:find('DROP FOREIGN KEY', 1, true) ~= nil
        or entry.sql:find('DROP CONSTRAINT', 1, true) ~= nil
end)
local uniqueIndex = indexOf(trace, function(entry)
    return entry.sql:find('DROP INDEX', 1, true) ~= nil
end)
local columnIndex = indexOf(trace, function(entry)
    return entry.sql:find('DROP COLUMN', 1, true) ~= nil
end)
assert(foreignIndex and uniqueIndex and columnIndex, 'dropForeignId must remove existing FK, unique index, and column')
assert(foreignIndex < uniqueIndex and uniqueIndex < columnIndex,
    'dropForeignId must remove the FK before its supporting index and column')
assertContains(trace[foreignIndex].sql, 'legacy_table_ibfk_1',
    'dropForeign must discover the database-assigned name of a legacy inline constraint')

Database.query = originalQuery

do
    local originalDialect = Database.dialect
    local originalDriver = Database.config.driver
    local statements = {}
    Database.config.driver = 'postgres'
    Database.dialect = Dialects.resolve('postgres')
    Database.query = function(sql)
        if sql:find('JOIN pg_index i', 1, true) then
            return {{is_unique = true, column_name = 'parent_id'}}
        elseif sql:find('FROM pg_constraint', 1, true) then
            return {{constraint_name = 'legacy_table_parent_id_unique'}}
        end
        statements[#statements + 1] = sql
        return {}
    end

    Schema.dropUnique('legacy_table', 'parent_id')
    assert(#statements == 1, 'Postgres unique constraint should be dropped once')
    assertContains(statements[1], 'ALTER TABLE "legacy_table" DROP CONSTRAINT "legacy_table_parent_id_unique"',
        'Postgres unique constraints must be dropped through their owning table')

    Database.query = originalQuery
    Database.dialect = originalDialect
    Database.config.driver = originalDriver
end

do
    local statements = {}
    local indexIsUnique = true
    local indexColumn = 'sku'
    Database.query = function(sql, params)
        if sql:find('SELECT DATA_TYPE', 1, true) then
            if params[2] == 'sku' then
                return {{DATA_TYPE = 'varchar', COLUMN_TYPE = 'varchar(100)', IS_NULLABLE = 'NO', COLUMN_DEFAULT = nil}}
            end
            return {{DATA_TYPE = 'int', COLUMN_TYPE = 'int(11)', IS_NULLABLE = 'NO', COLUMN_DEFAULT = nil}}
        elseif sql:find('information_schema.COLUMNS', 1, true) then
            return {{count = 1}}
        elseif sql:find('information_schema.STATISTICS', 1, true) then
            return {{INDEX_NAME = 'shop_stock_sku_unique', NON_UNIQUE = indexIsUnique and 0 or 1,
                COLUMN_NAME = indexColumn}}
        elseif sql:find('information_schema.KEY_COLUMN_USAGE', 1, true) then
            return {}
        end
        statements[#statements + 1] = sql
        return {}
    end

    Schema.table('shop_stock', function(table)
        table:string('sku', 100)
        table:integer('max_qty')
        table:unique('sku')
    end)
    assert(#statements == 0,
        'retrying a partially applied add-column/index migration must skip DDL already present')

    Database.query = function(sql, params)
        if sql:find('SELECT DATA_TYPE', 1, true) then
            return {{DATA_TYPE = 'varchar', COLUMN_TYPE = 'varchar(50)', IS_NULLABLE = 'NO', COLUMN_DEFAULT = nil}}
        end
        statements[#statements + 1] = sql
        return {}
    end
    local ok, err = pcall(function()
        Schema.table('shop_stock', function(table) table:string('sku', 100) end)
    end)
    assert(not ok and tostring(err):find('does not match', 1, true),
        'retry must fail safely when an existing same-named column has a different definition')

    Database.query = function(sql, params)
        if sql:find('SELECT DATA_TYPE', 1, true) then
            if params[2] == 'sku' then
                return {{DATA_TYPE = 'varchar', COLUMN_TYPE = 'varchar(100)', IS_NULLABLE = 'NO', COLUMN_DEFAULT = nil}}
            end
            return {{DATA_TYPE = 'int', COLUMN_TYPE = 'int(11)', IS_NULLABLE = 'NO', COLUMN_DEFAULT = nil}}
        elseif sql:find('information_schema.COLUMNS', 1, true) then
            return {{count = 1}}
        elseif sql:find('information_schema.STATISTICS', 1, true) then
            return {{INDEX_NAME = 'shop_stock_sku_unique', NON_UNIQUE = 1, COLUMN_NAME = 'sku'}}
        end
        statements[#statements + 1] = sql
        return {}
    end
    ok, err = pcall(function()
        Schema.table('shop_stock', function(table)
            table:string('sku', 100)
            table:unique('sku')
        end)
    end)
    assert(not ok and tostring(err):find('existing index', 1, true),
        'retry must fail safely when an existing same-named index is not unique')

    Database.query = originalQuery
end

do
    local originalTable = Schema.table
    local originalHasColumn = Schema.hasColumn
    local originalHasUniqueIndex = Schema.hasUniqueIndex
    local declarations = {columns = {}, unique = nil}
    Schema.hasColumn = function() return true end
    Schema.hasUniqueIndex = function() return true end
    Schema.table = function(tableName, callback)
        assert(tableName == 'interactions')
        local blueprint = {}
        local lastColumn
        function blueprint:string(name, length)
            lastColumn = {kind = 'string', length = length}
            declarations.columns[name] = lastColumn
            return self
        end
        function blueprint:integer(name)
            lastColumn = {kind = 'integer'}
            declarations.columns[name] = lastColumn
            return self
        end
        function blueprint:uuid(name)
            lastColumn = {kind = 'uuid'}
            declarations.columns[name] = lastColumn
            return self
        end
        function blueprint:nullable()
            lastColumn.nullable = true
            return self
        end
        function blueprint:unique(columns)
            declarations.unique = columns
            return self
        end
        callback(blueprint)
    end

    local migration = dofile(ROOT .. '/core/server/database/migrations/2026_08_17_180000_add_owner_to_interactions_table.lua')
    migration.up()
    Schema.table = originalTable
    Schema.hasColumn = originalHasColumn
    Schema.hasUniqueIndex = originalHasUniqueIndex

    assert(declarations.columns.owner_type and declarations.columns.owner_type.kind == 'string' and
           declarations.columns.owner_type.length == 50 and declarations.columns.owner_type.nullable,
        'owner migration must declare owner_type for Schema.table drift validation')
    assert(declarations.columns.owner_id and declarations.columns.owner_id.kind == 'uuid' and
           declarations.columns.owner_id.nullable,
        'owner migration must declare owner_id for Schema.table drift validation')
    assert(declarations.unique and declarations.unique[1] == 'owner_type' and declarations.unique[2] == 'owner_id',
        'owner migration must declare the owner pair unique index for drift validation')
end

do
    local originalDialect = Database.dialect
    local originalDriver = Database.config.driver
    Database.config.driver = 'postgres'
    Database.dialect = Dialects.resolve('postgres')
    Database.query = function(sql)
        if sql:find('FROM pg_constraint con', 1, true) then
            assert(not sql:find('ccu.ordinal_position', 1, true),
                'Postgres FK introspection must not use a nonexistent constraint_column_usage ordinal')
            return {{constraint_name = 'child_parent_id_foreign', referenced_table_name = 'parents',
                referenced_column_name = 'id', delete_rule_code = 'r', update_rule_code = 'r'}}
        end
        return {}
    end
    local ok, err = pcall(function()
        Schema.table('child', function(table)
            table:foreignId('parent_id'):constrained('parents'):onDelete('CASCADE')
        end)
    end)
    assert(not ok and tostring(err):find('update/delete rules', 1, true),
        'an existing Postgres FK with a different delete rule must not be silently accepted')
    Database.query = originalQuery
    Database.dialect = originalDialect
    Database.config.driver = originalDriver
end

do
    local originalQuery = Database.query
    Database.query = function(sql)
        if sql:find('SELECT DATA_TYPE', 1, true) then
            return {{DATA_TYPE = 'int', COLUMN_TYPE = 'int(11)', IS_NULLABLE = 'NO', COLUMN_DEFAULT = nil}}
        end
        return {}
    end
    local ok, err = pcall(function()
        Schema.assertColumnDefinition('player_illnesses', 'onset_at', 'timestamp', {}, false)
    end)
    assert(not ok and tostring(err):find('does not match', 1, true),
        'an existing INT illness timestamp must stop migration completion without altering stored data')
    Database.query = originalQuery
end

do
    local originalQuery = Database.query
    local actualDefault = '1'
    Database.query = function(sql)
        if sql:find('SELECT DATA_TYPE', 1, true) then
            return {{DATA_TYPE = 'varchar', COLUMN_TYPE = 'varchar(100)', IS_NULLABLE = 'NO',
                COLUMN_DEFAULT = actualDefault}}
        end
        error('unexpected schema safety query: ' .. tostring(sql))
    end

    local ok, err = pcall(function()
        Schema.assertColumnDefinition('defaults', 'label', 'string', {length = 100}, false, 'true')
    end)
    assert(not ok and tostring(err):find('does not match', 1, true),
        'string defaults "true" and "1" must remain distinct during drift checks')

    actualDefault = 'true'
    Schema.assertColumnDefinition('defaults', 'label', 'string', {length = 100}, false, 'true')
    Database.query = originalQuery
end

print('schema safety checks passed')
