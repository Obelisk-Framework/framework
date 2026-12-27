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
local originalObelisk = Obelisk
local originalAddEventHandler = AddEventHandler
local originalWait = Wait
local originalIsDuplicityVersion = IsDuplicityVersion
local output = {}
local handlers = {}

IsDuplicityVersion = function() return true end
dofile(ROOT .. '/core/shared/Obelisk.lua')
AddEventHandler = function(name, callback) handlers[name] = callback end
Wait = function() end
Database = {init = function() databaseInitCalled = true end}
MigrationService = {runPackages = function() migrationRunCalled = true end}
Storage = {init = function() error('storage must not initialize before the required module check') end}
ItemService = nil
print = function(message) output[#output + 1] = tostring(message) end

local ok, err = pcall(dofile, ROOT .. '/core/server/bootstrap.lua')

local deferred = {calls = 0}
function deferred.defer() deferred.calls = deferred.calls + 1 end
function deferred.done(reason) deferred.reason = reason; deferred.done = true end
handlers.playerConnecting('Player', '', deferred)

print = originalPrint
Database = originalDatabase
MigrationService = originalMigrationService
Storage = originalStorage
ItemService = originalItemService
Obelisk = originalObelisk
AddEventHandler = originalAddEventHandler
Wait = originalWait
IsDuplicityVersion = originalIsDuplicityVersion

assert(ok, tostring(err))
assert(not databaseInitCalled, 'database must not be initialized when ItemService is missing')
assert(not migrationRunCalled, 'migrations must not run when ItemService is missing')
local message = table.concat(output, '\n')
assert(message:find('oblsk_items', 1, true), 'startup failure should name the required module')
assert(message:find('modules/*?/server/**/*.lua', 1, true), 'startup failure should name the manifest glob to inspect')
assert(message:find('modules tree mount', 1, true), 'startup failure should name the resource mount to inspect')
assert(deferred.calls == 1, 'playerConnecting should defer before checking readiness')
assert(deferred.done, 'failed startup should complete the deferral')
assert(deferred.reason:find('failed to start', 1, true), 'failed startup should reject the connection')

print('bootstrap preflight checks passed')
