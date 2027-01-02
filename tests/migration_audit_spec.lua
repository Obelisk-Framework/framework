--- Runs every migration file's up() against a stubbed Schema/Database and
--- asserts none of them error. This is what actually catches a stray call
--- to the removed Blueprint:notNullable() — a plain dofile() would not,
--- since dofile only defines the up()/down() closures, it doesn't call them.
---
--- Run from the repository root:  lua5.4 tests/migration_audit_spec.lua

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

local AuditMigrations = dofile(scriptDir .. 'support/audit_migrations.lua')

-- These migration files are audited independently with no live catalog. Give
-- the two rename migrations the legacy shape they expect and make the health
-- migration time-column assertions structural no-ops here; exact matching
-- is covered separately by schema_safety_spec and the MariaDB integration.
local originalHasColumn = Schema.hasColumn
local originalAssertColumnDefinition = Schema.assertColumnDefinition
local originalRenameColumn = Schema.renameColumn
local columns = {
    actions = {action_id = true},
    policies = {policy_id = true},
}
Schema.hasColumn = function(tableName, columnName)
    if columns[tableName] then return columns[tableName][columnName] == true end
    return originalHasColumn(tableName, columnName)
end
Schema.assertColumnDefinition = function() return true end
Schema.renameColumn = function(tableName, from, to)
    columns[tableName] = columns[tableName] or {}
    columns[tableName][from] = nil
    columns[tableName][to] = true
end

local result = AuditMigrations.run(ROOT .. '/core/server/database/migrations')

Schema.hasColumn = originalHasColumn
Schema.assertColumnDefinition = originalAssertColumnDefinition
Schema.renameColumn = originalRenameColumn

if #result.failed > 0 then
    print('FAILED migrations:')
    for _, f in ipairs(result.failed) do
        print('  ' .. f.file .. ': ' .. f.error)
    end
    os.exit(1)
end

-- Exercise the new additive migration against legacy-shaped rows. It must
-- backfill the stable key without changing primary keys or pivot references.
do
    local migrationColumns = {
        actions = {name = true},
        policies = {name = true},
    }
    local rows = {
        actions = {{id = 42, name = 'legacy-open'}},
        policies = {{id = 73, name = 'legacy-admin'}},
    }
    local actionPolicy = {{id = 19, action_id = 'legacy-open', policy_id = 'legacy-admin'}}
    local uniqueTables = {}
    local savedHasColumn, savedTable, savedQuery = Schema.hasColumn, Schema.table, Database.query

    Schema.hasColumn = function(tableName, columnName)
        return migrationColumns[tableName] and migrationColumns[tableName][columnName] == true
    end
    Schema.table = function(tableName, callback)
        local blueprint = {}
        function blueprint:string(columnName)
            migrationColumns[tableName][columnName] = true
            return self
        end
        function blueprint:nullable() return self end
        function blueprint:unique() uniqueTables[tableName] = true; return self end
        callback(blueprint)
    end
    Database.query = function(sql)
        local tableName = sql:match('UPDATE `([^`]+)`')
        assert(tableName and rows[tableName], 'unexpected migration query: ' .. tostring(sql))
        for _, row in ipairs(rows[tableName]) do
            if row.identifier == nil or row.identifier == '' then row.identifier = row.name end
        end
        return {}
    end

    local ok, err = pcall(function()
        dofile(ROOT .. '/core/server/database/migrations/2027_01_02_000001_add_action_registry_identifiers.lua').up()
        assert(rows.actions[1].id == 42 and rows.actions[1].identifier == 'legacy-open',
            'action ID or legacy action identifier changed during migration')
        assert(rows.policies[1].id == 73 and rows.policies[1].identifier == 'legacy-admin',
            'policy ID or legacy policy identifier changed during migration')
        assert(actionPolicy[1].action_id == 'legacy-open' and actionPolicy[1].policy_id == 'legacy-admin',
            'legacy policy pivot reference changed during migration')
        assert(uniqueTables.actions and uniqueTables.policies, 'stable identifiers must be unique')
    end)

    Schema.hasColumn, Schema.table, Database.query = savedHasColumn, savedTable, savedQuery
    if not ok then
        print('FAILED stable identifier migration data check: ' .. tostring(err))
        os.exit(1)
    end
end

print(#result.passed .. ' migration files passed audit, 0 failed')
os.exit(0)
