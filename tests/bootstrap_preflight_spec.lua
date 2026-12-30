--- Core bootstrap must reach database startup without the optional items module.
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
Database = {init = function() databaseInitCalled = true; return false end}
MigrationService = {runPackages = function() migrationRunCalled = true end}
Storage = {init = function() return true end}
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
assert(databaseInitCalled, 'core should attempt database startup when ItemService is missing')
assert(not migrationRunCalled, 'migrations should not run when the database is unavailable')
local message = table.concat(output, '\n')
assert(message:find('no database connector available', 1, true), 'database failure should determine startup failure')
assert(not message:find('ItemService', 1, true), 'core startup should not depend on the items module')
assert(deferred.calls == 1, 'playerConnecting should defer while startup is pending')
assert(deferred.done, 'failed startup should complete the deferral')
assert(deferred.reason:find('failed to start', 1, true), 'failed startup should reject the connection')

print('bootstrap preflight checks passed')
