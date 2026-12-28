--- Exercises playerConnecting against pending, successful, and failed startup.
--- Run from the repository root: lua5.4 tests/bootstrap_readiness_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')

local globals = {
    'Obelisk', 'IsDuplicityVersion', 'AddEventHandler', 'Wait', 'Citizen',
    'Storage', 'ItemService', 'Database', 'LoadResourceFile', 'Schema',
    'MigrationService', 'ActionService', 'EntityStreamerService',
    'SchedulerService', 'WeatherService', 'SetNuiFocus', 'PluginService', 'print',
}
local saved = {}
for _, name in ipairs(globals) do saved[name] = _G[name] end

local function boot(databaseAvailable)
    local handlers, threads = {}, {}
    local files = {
        ['modules/registry.json'] = '{"modules":[]}',
        ['plugins/registry.json'] = '{"plugins":[]}',
        ['core/server/database/migrations.json'] = '{"migrations":[]}',
    }

    IsDuplicityVersion = function() return true end
    Obelisk = nil
    dofile(ROOT .. '/core/shared/Obelisk.lua')
    dofile(ROOT .. '/core/server/Services/PluginService.lua')
    AddEventHandler = function(name, callback) handlers[name] = callback end
    Wait = function() end
    Citizen = {CreateThread = function(callback) threads[#threads + 1] = callback end}
    print = function() end
    Storage = {init = function() return true end}
    ItemService = {}
    Database = {
        init = function() return databaseAvailable end,
        markReady = function() return true end,
    }
    LoadResourceFile = function(_, path) return files[path] end
    Schema = {hasTable = function() return true end}
    MigrationService = {runPackages = function() return true end}
    ActionService = {flushPendingRegistrations = function() end, register = function() end}
    EntityStreamerService = {init = function() end}
    SchedulerService = {startTickLoop = function() end}
    WeatherService = {
        boot = function() end,
        startTick = function() end,
        startExposureTick = function() end,
    }

    dofile(ROOT .. '/core/server/bootstrap.lua')
    return Obelisk, handlers.playerConnecting, threads[1]
end

local function connection(handler)
    local result = {deferred = false, done = false, reason = 'unset'}
    local deferrals = {
        defer = function() result.deferred = true end,
        done = function(reason) result.done = true; result.reason = reason end,
    }
    handler('Player', '', deferrals)
    return result
end

local ready, connect, runBoot = boot(true)
local pending = connection(connect)
assert(pending.deferred and not pending.done, 'connection must wait while boot is pending')
runBoot()
assert(ready.isReady(), 'successful boot should mark the framework ready')
assert(pending.done and pending.reason == nil, 'successful boot should accept the connection')
local lateSuccess = connection(connect)
assert(lateSuccess.done and lateSuccess.reason == nil, 'late connection should be accepted without a reason')

local failed, failedConnect, runFailedBoot = boot(false)
local waitingFailure = connection(failedConnect)
runFailedBoot()
assert(not failed.isReady(), 'failed boot must remain not ready')
assert(waitingFailure.done and waitingFailure.reason:find('failed to start', 1, true),
    'pending connection should be rejected after startup fails')
local lateFailure = connection(failedConnect)
assert(lateFailure.done and lateFailure.reason:find('failed to start', 1, true),
    'connection after failed boot should be rejected immediately')

IsDuplicityVersion = function() return false end
Citizen = {CreateThread = function(callback) runBoot = callback end}
Obelisk = nil
dofile(ROOT .. '/core/shared/Obelisk.lua')
SetNuiFocus = function() end
dofile(ROOT .. '/core/client/bootstrap.lua')
runBoot()
assert(Obelisk.isReady(), 'client bootstrap should settle readiness after setup')

Citizen = {CreateThread = function(callback) runBoot = callback end}
Obelisk = nil
dofile(ROOT .. '/core/shared/Obelisk.lua')
SetNuiFocus = function() error('NUI unavailable') end
local clientFailure
Obelisk.ready(function(success, reason)
    if not success then clientFailure = reason end
end)
dofile(ROOT .. '/core/client/bootstrap.lua')
runBoot()
assert(not Obelisk.isReady() and clientFailure, 'client startup exceptions should settle failure')

for _, name in ipairs(globals) do _G[name] = saved[name] end
io.write('bootstrap readiness checks passed\n')
