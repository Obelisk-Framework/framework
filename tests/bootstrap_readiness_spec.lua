--- Exercises playerConnecting against pending, successful, and failed startup.
--- Run from the repository root: lua5.4 tests/bootstrap_readiness_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')

local globals = {
    'Obelisk', 'IsDuplicityVersion', 'AddEventHandler', 'Wait', 'Citizen',
    'Storage', 'ItemService', 'Database', 'LoadResourceFile', 'Schema',
    'MigrationService', 'ActionService', 'EntityStreamerService',
    'SchedulerService', 'WeatherService', 'InteractionService', 'SetNuiFocus', 'PluginService', 'LifecycleService', 'print',
}
local saved = {}
for _, name in ipairs(globals) do saved[name] = _G[name] end

local function boot(databaseAvailable, withItems)
    local handlers, threads = {}, {}
    local startupEvents = {}
    local files = {
        ['modules/registry.json'] = '{"modules":[]}',
        ['plugins/registry.json'] = '{"plugins":[]}',
        ['core/server/database/migrations.json'] = '{"migrations":[]}',
    }

    IsDuplicityVersion = function() return true end
    Obelisk = nil
    dofile(ROOT .. '/core/shared/Obelisk.lua')
    dofile(ROOT .. '/core/server/Services/PluginService.lua')
    dofile(ROOT .. '/core/server/Services/LifecycleService.lua')
    local runLifecycle = LifecycleService.run
    LifecycleService.run = function(phase, ...)
        local succeeded, err = runLifecycle(phase, ...)
        if phase == 'boot' and succeeded then
            startupEvents[#startupEvents + 1] = 'lifecycle_boot'
        end
        return succeeded, err
    end
    AddEventHandler = function(name, callback) handlers[name] = callback end
    Wait = function() end
    Citizen = {CreateThread = function(callback) threads[#threads + 1] = callback end}
    print = function() end
    Storage = {init = function() return true end}
    if withItems == false then ItemService = nil else ItemService = {} end
    Database = {
        init = function() return databaseAvailable end,
        markReady = function() return true end,
    }
    LoadResourceFile = function(_, path) return files[path] end
    Schema = {hasTable = function() return true end}
    MigrationService = {runPackages = function() return true end}
    ActionService = {flushPendingRegistrations = function() end, register = function() end}
    EntityStreamerService = {init = function() end}
    InteractionService = {restoreFromDatabase = function() startupEvents[#startupEvents + 1] = 'interaction_restore' end}
    SchedulerService = {startTickLoop = function() startupEvents[#startupEvents + 1] = 'scheduler_start' end}
    WeatherService = {
        boot = function() end,
        startTick = function() end,
        startExposureTick = function() end,
    }

    dofile(ROOT .. '/core/server/bootstrap.lua')
    return Obelisk, handlers.playerConnecting, threads[1], startupEvents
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

local ready, connect, runBoot, startupEvents = boot(true)
local pending = connection(connect)
assert(pending.deferred and not pending.done, 'connection must wait while boot is pending')
runBoot()
assert(ready.isReady(), 'successful boot should mark the framework ready')
local startupOrder = table.concat(startupEvents, ',')
assert(startupOrder == 'lifecycle_boot,interaction_restore,scheduler_start',
    'startup must complete lifecycle boot, restore interactions once, then start scheduler; got ' .. startupOrder)
assert(pending.done and pending.reason == nil, 'successful boot should accept the connection')
local lateSuccess = connection(connect)
assert(lateSuccess.done and lateSuccess.reason == nil, 'late connection should be accepted without a reason')

local coreWithoutItems, _, runCoreWithoutItems = boot(true, false)
runCoreWithoutItems()
assert(coreWithoutItems.isReady(), 'core startup should succeed without the items module')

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

LifecycleService = dofile(ROOT .. '/core/server/Services/LifecycleService.lua')
local lifecycleEvents = {}
local lifecycleContext = {label = 'context'}
for _, name in ipairs({'app', 'base'}) do
    LifecycleService.register('plugin', name, {
        register = function(context) lifecycleEvents[#lifecycleEvents + 1] = 'register:' .. name .. ':' .. context.label end,
        boot = function() lifecycleEvents[#lifecycleEvents + 1] = 'boot:' .. name end,
        start = function() lifecycleEvents[#lifecycleEvents + 1] = 'start:' .. name end,
        stop = function() lifecycleEvents[#lifecycleEvents + 1] = 'stop:' .. name end,
    })
end
LifecycleService.register('module', 'items', {
    register = function() lifecycleEvents[#lifecycleEvents + 1] = 'register:items' end,
    boot = function() lifecycleEvents[#lifecycleEvents + 1] = 'boot:items' end,
    start = function() lifecycleEvents[#lifecycleEvents + 1] = 'start:items' end,
    stop = function() lifecycleEvents[#lifecycleEvents + 1] = 'stop:items' end,
})
local componentOrder = {
    {kind = 'module', name = 'items'},
    {kind = 'plugin', name = 'base'},
    {kind = 'plugin', name = 'app'},
}
assert(LifecycleService.run('register', componentOrder, lifecycleContext))
assert(LifecycleService.run('boot') and LifecycleService.run('start'))
assert(LifecycleService.run('stop'))
assert(table.concat(lifecycleEvents, ',') == table.concat({
    'register:items', 'register:base:context', 'register:app:context',
    'boot:items', 'boot:base', 'boot:app', 'start:items', 'start:base', 'start:app',
    'stop:app', 'stop:base', 'stop:items',
}, ','), 'lifecycle phases should run in dependency order and stop in reverse')

LifecycleService = dofile(ROOT .. '/core/server/Services/LifecycleService.lua')
local stoppedAfterBootError = false
LifecycleService.register('module', 'broken', {
    boot = function() error('boot failed') end,
    stop = function() stoppedAfterBootError = true end,
})
assert(LifecycleService.run('register', {{kind = 'module', name = 'broken'}}))
local booted, bootError = LifecycleService.run('boot')
assert(not booted and bootError:find('boot failed', 1, true), 'boot exceptions should fail the lifecycle')
assert(not LifecycleService.run('start'), 'start cannot run after a failed boot')
assert(LifecycleService.run('stop') and stoppedAfterBootError, 'stop still runs after a startup failure')

for _, name in ipairs(globals) do _G[name] = saved[name] end
io.write('bootstrap readiness checks passed\n')
