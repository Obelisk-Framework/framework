--- The connector must be usable for migrations while application work waits
--- until all migrations and core boot setup have completed.
--- Run from the repository root: lua5.4 tests/database_readiness_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')

local originalGetResourceState = GetResourceState
local originalConvar = GetConvar
local originalExports = exports

local capturedQuery
exports.oxmysql = {
    executeSync = function(_, sql, params)
        capturedQuery = {sql = sql, params = params}
        return {}
    end,
}
GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end
GetConvar = function(_, default) return default end

assert(Database.init(), 'a started connector should be available to migrations')
assert(Database.connector == 'oxmysql', 'Database.init must retain the usable connector')
assert(not Database.isReady(), 'connector detection must not release application work')
Database.query('CREATE TABLE migration_probe (id INT)', {})
assert(capturedQuery and capturedQuery.sql == 'CREATE TABLE migration_probe (id INT)',
    'migrations must be able to query while Database.isReady() is false')

local callbackOrder = {}
assert(Database.onReady(function() callbackOrder[#callbackOrder + 1] = 'queued' end))
assert(#callbackOrder == 0, 'onReady callback must wait until migrations finish')
assert(Database.markReady(), 'markReady should succeed with a connector')
assert(Database.isReady(), 'markReady should release application work')
assert(table.concat(callbackOrder, ',') == 'queued', 'queued callbacks should run once after readiness')

Database.markNotReady()
assert(not Database.isReady(), 'startup failure must keep application readiness false')
Database.onReady(function() callbackOrder[#callbackOrder + 1] = 'after-retry' end)
assert(#callbackOrder == 1, 'callback registered while not-ready must remain queued')
assert(Database.markReady())
assert(table.concat(callbackOrder, ',') == 'queued,after-retry', 'queued callback should run after a successful retry')

exports.oblsk_connector = {isReady = function() return false end}
GetResourceState = function(name) return name == 'oblsk_connector' and 'started' or 'stopped' end
assert(not Database.init(), 'a started but unconfigured sidecar must not be accepted')
assert(Database.connector == nil, 'failed connector readiness must clear the usable connector')
assert(not Database.isReady(), 'failed connector initialization must remain not-ready')

GetResourceState = originalGetResourceState
GetConvar = originalConvar
exports = originalExports
print('database readiness checks passed')
