--- Missing required ItemService must stop bootstrap before it mutates schema.
--- Run from the repository root: lua5.4 tests/bootstrap_preflight_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')

local databaseInitCalled = false
local migrationRunCalled = false
local originalDatabase = Database
local originalMigrationService = MigrationService
local originalStorage = Storage
local originalItemService = ItemService
local originalPrint = print
local output = {}

Database = {init = function() databaseInitCalled = true end}
MigrationService = {runPackages = function() migrationRunCalled = true end}
Storage = {init = function() error('storage must not initialize before the required module check') end}
ItemService = nil
print = function(message) output[#output + 1] = tostring(message) end

local ok, err = pcall(dofile, ROOT .. '/core/server/bootstrap.lua')

print = originalPrint
Database = originalDatabase
MigrationService = originalMigrationService
Storage = originalStorage
ItemService = originalItemService

assert(ok, tostring(err))
assert(not databaseInitCalled, 'database must not be initialized when ItemService is missing')
assert(not migrationRunCalled, 'migrations must not run when ItemService is missing')
local message = table.concat(output, '\n')
assert(message:find('oblsk_items', 1, true), 'startup failure should name the required module')
assert(message:find('modules/*?/server/**/*.lua', 1, true), 'startup failure should name the manifest glob to inspect')
assert(message:find('modules tree mount', 1, true), 'startup failure should name the resource mount to inspect')

print('bootstrap preflight checks passed')
