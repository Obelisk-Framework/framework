--- Unit tests for InteractionService DB-id tracking and use-hook behavior.
--- Run from the repository root:  lua5.4 tests/interaction_service_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')

-- InteractionService only needs Obelisk.emitClient (broadcast on
-- register/unregister/update) to load and run -- no ORM/DB dependency in
-- this file at all, so no need to load the ORM stack here.
_G.Obelisk = _G.Obelisk or {}
_G.Obelisk.emitClient = function() end
_G.Obelisk.onClient = function() end

dofile(ROOT .. '/core/server/Services/InteractionService.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(actual, expected, msg)
    if actual ~= expected then
        error((msg or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end

local translatedPlayer = dofile(scriptDir .. 'support/translated_player.lua')(ROOT)

--- Resets InteractionService's module-level state between tests (it's a
--- global singleton, so state would otherwise leak across test cases).
local function withFreshState(fn)
    InteractionService.registry = {}
    InteractionService.byDbId = {}
    InteractionService.nextId = 1
    fn()
end

test('registerFromDb: tracks the mapping and tags the registry entry', function()
    withFreshState(function()
        local liveId = InteractionService.registerFromDb(42, { x = 1, y = 2, z = 3, label = 'Pump' })
        eq(InteractionService.registry[liveId].dbInteractionId, 42)
        eq(#InteractionService.byDbId[42], 1)
        eq(InteractionService.byDbId[42][1], liveId)
    end)
end)

test('restoreFromDatabase: restores enabled rows with loaded handlers and stored data only', function()
    withFreshState(function()
        local rows = {
            { id = 11, x = 1, y = 2, z = 3, range = 4, label = 'Stored label', action_id = 'test:open', options = { mode = 'stored' }, enabled = 1 },
            { id = 12, x = 1, y = 2, z = 3, action_id = 'test:open', enabled = 0 },
            { id = 13, x = 1, y = 2, z = 3, action_id = 'plugin:not_loaded', enabled = 1 },
            { id = 14, x = 1, y = 2, z = 3, enabled = 1 },
        }
        local previousInteraction, previousActionService = Interaction, ActionService
        Interaction = { all = function() return rows end }
        ActionService = { exists = function(actionId) return actionId == 'test:open' end }

        eq(InteractionService.restoreFromDatabase(), 1)
        local liveId = InteractionService.byDbId[11][1]
        local restored = InteractionService.registry[liveId]
        eq(restored.x, 1)
        eq(restored.range, 4)
        eq(restored.label, 'Stored label')
        eq(restored.action, 'test:open')
        eq(restored.options.mode, 'stored')
        eq(InteractionService.byDbId[12], nil)
        eq(InteractionService.byDbId[13], nil)
        eq(InteractionService.byDbId[14], nil)
        eq(rows[2].id, 12, 'disabled row stays in storage')
        eq(rows[2].enabled, 0, 'disabled row remains disabled')
        eq(rows[3].id, 13, 'row with an unloaded action stays in storage')
        eq(rows[3].action_id, 'plugin:not_loaded', 'unloaded action remains unchanged')
        eq(rows[4].id, 14, 'row without an action stays in storage')
        eq(rows[4].action_id, nil, 'row without an action remains without one')

        eq(InteractionService.restoreFromDatabase(), 0, 'repeated restoration must not duplicate live rows')
        eq(#InteractionService.byDbId[11], 1)
        Interaction, ActionService = previousInteraction, previousActionService
    end)
end)

test('restoreFromDatabase: skips rows already registered by a plugin', function()
    withFreshState(function()
        local previousInteraction, previousActionService = Interaction, ActionService
        Interaction = { all = function() return {
            { id = 15, x = 1, y = 2, z = 3, action_id = 'test:open', enabled = 1 },
        } end }
        ActionService = { exists = function() return true end }
        local existingId = InteractionService.registerFromDb(15, { x = 1, y = 2, z = 3, action = 'test:plugin' })

        eq(InteractionService.restoreFromDatabase(), 0)
        eq(#InteractionService.byDbId[15], 1)
        eq(InteractionService.registry[existingId].action, 'test:plugin')
        Interaction, ActionService = previousInteraction, previousActionService
    end)
end)

test('registerFromDb: one dbId can back multiple live registrations (oblsk_shop case)', function()
    withFreshState(function()
        local liveId1 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1, action = 'shop:open' })
        local liveId2 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1, action = 'shop:crackSafe' })
        eq(#InteractionService.byDbId[7], 2)
        eq(InteractionService.byDbId[7][1], liveId1)
        eq(InteractionService.byDbId[7][2], liveId2)
        eq(InteractionService.registry[liveId1].action, 'shop:open')
        eq(InteractionService.registry[liveId2].action, 'shop:crackSafe')
    end)
end)

test('unregisterById: removes all live registrations tied to dbId', function()
    withFreshState(function()
        local liveId1 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1 })
        local liveId2 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1 })
        InteractionService.unregisterById(7)
        eq(InteractionService.registry[liveId1], nil)
        eq(InteractionService.registry[liveId2], nil)
        eq(InteractionService.byDbId[7], nil)
    end)
end)

test('unregisterById: no-op for an unknown dbId (no crash)', function()
    withFreshState(function()
        InteractionService.unregisterById(999)
        eq(true, true)
    end)
end)

test('updateByDbId: patches every live registration tied to dbId', function()
    withFreshState(function()
        local liveId1 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1, range = 2.0 })
        local liveId2 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1, range = 2.0 })
        InteractionService.updateByDbId(7, { x = 10, y = 20, z = 30, range = 5.0 })
        eq(InteractionService.registry[liveId1].x, 10)
        eq(InteractionService.registry[liveId1].range, 5.0)
        eq(InteractionService.registry[liveId2].x, 10)
        eq(InteractionService.registry[liveId2].range, 5.0)
    end)
end)

test('setEnabledByDbId: fans out enabled/disabled to every tied live registration', function()
    withFreshState(function()
        local liveId1 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1 })
        local liveId2 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1 })
        InteractionService.setEnabledByDbId(7, false)
        eq(InteractionService.registry[liveId1].enabled, false)
        eq(InteractionService.registry[liveId2].enabled, false)
    end)
end)

test('unregistering one of several live ids individually does not break a later unregisterById call', function()
    withFreshState(function()
        local liveId1 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1 })
        local liveId2 = InteractionService.registerFromDb(7, { x = 1, y = 1, z = 1 })

        -- Direct unregister() on just one of the two, bypassing unregisterById.
        InteractionService.unregister(liveId1)
        eq(InteractionService.registry[liveId1], nil)
        eq(#InteractionService.byDbId[7], 1)
        eq(InteractionService.byDbId[7][1], liveId2)

        -- A later unregisterById call must not double-free or crash on the
        -- already-removed liveId1, and must still clean up liveId2.
        local ok = pcall(InteractionService.unregisterById, 7)
        eq(ok, true)
        eq(InteractionService.registry[liveId2], nil)
        eq(InteractionService.byDbId[7], nil)
    end)
end)

test('unregister: plain (non-DB) registrations are unaffected by byDbId bookkeeping', function()
    withFreshState(function()
        local liveId = InteractionService.register({ x = 1, y = 1, z = 1 })
        InteractionService.unregister(liveId)
        eq(InteractionService.registry[liveId], nil)
    end)
end)

local function withUseEnvironment(fn)
    local names = {'GetPlayerPed', 'GetEntityCoords', 'vector3', 'PolicyService', 'ActionService', 'Hooks'}
    local saved = {}
    for _, name in ipairs(names) do saved[name] = _G[name] end

    local zeroDistance = setmetatable({}, {__len = function() return 0 end})
    local position = setmetatable({}, {__sub = function() return zeroDistance end})

    _G.GetPlayerPed = function(source) eq(source, 12); return 101 end
    _G.GetEntityCoords = function(ped) eq(ped, 101); return {x = 0, y = 0, z = 0} end
    _G.vector3 = function() return position end
    _G.PolicyService = {check = function(_player, _type, _id, callback) callback(true) end}
    _G.ActionService = {execute = function() return false, 'error' end}

    local hookCalls = 0
    _G.Hooks = {runHook = function(name, callback)
        if name == 'interaction:use' then hookCalls = hookCalls + 1 end
        callback({})
    end}

    local ok, err = pcall(fn, function() return hookCalls end)
    for _, name in ipairs(names) do _G[name] = saved[name] end
    if not ok then error(err, 2) end
end

test('use: interaction:use runs only after a successful associated action', function()
    withUseEnvironment(function(getHookCalls)
        withFreshState(function()
            local player = {getSource = function() return 12 end}
            local interactionId = InteractionService.register({x = 0, y = 0, z = 0, action = 'test:open'})

            InteractionService.use(player, interactionId)
            eq(getHookCalls(), 0)

            ActionService.execute = function() return true, 'ok' end
            InteractionService.use(player, interactionId)
            eq(getHookCalls(), 1)
        end)
    end)
end)

test('use: interaction without an action still runs interaction:use', function()
    withUseEnvironment(function(getHookCalls)
        withFreshState(function()
            local player = {getSource = function() return 12 end}
            local interactionId = InteractionService.register({x = 0, y = 0, z = 0})
            InteractionService.use(player, interactionId)
            eq(getHookCalls(), 1)
        end)
    end)
end)

test('use: persisted interaction policy checks use the database id', function()
    withUseEnvironment(function()
        withFreshState(function()
            local player = {getSource = function() return 12 end}
            local checkedId
            PolicyService.check = function(_, resourceType, resourceId, callback)
                eq(resourceType, 'interaction')
                checkedId = resourceId
                callback(true)
            end
            ActionService.execute = function() return true, 'ok' end
            local liveId = InteractionService.registerFromDb(42, {x = 0, y = 0, z = 0, action = 'test:open'})

            InteractionService.use(player, liveId)
            eq(checkedId, 42)
        end)
    end)
end)

test('use: localizes default denial and preserves custom reason', function()
    local originalRegistry = InteractionService.registry
    local originalPolicyService, originalNotificationService = PolicyService, NotificationService
    local originalGetPlayerPed, originalGetEntityCoords, originalVector3 = GetPlayerPed, GetEntityCoords, vector3
    local denialReason, notifications = nil, {}
    local zeroDistance = setmetatable({}, { __len = function() return 0 end })

    PolicyService = { check = function(_, _, _, callback) callback(false, denialReason) end }
    NotificationService = { notify = function(_, notification) notifications[#notifications + 1] = notification end }
    GetPlayerPed = function(source) return source end
    GetEntityCoords = function() return { x = 0, y = 0, z = 0 } end
    vector3 = function()
        return setmetatable({}, { __sub = function() return zeroDistance end })
    end
    InteractionService.registry = {
        [1] = { enabled = true, x = 0, y = 0, z = 0, range = 2 },
    }

    local player = translatedPlayer('de')
    InteractionService.use(player, 1)
    eq(notifications[1].title, 'Zugriff verweigert')
    eq(notifications[1].description, 'Du kannst diese Interaktion nicht verwenden')

    denialReason = 'You need a key'
    InteractionService.use(player, 1)
    eq(notifications[2].description, 'You need a key')

    InteractionService.registry = originalRegistry
    PolicyService, NotificationService = originalPolicyService, originalNotificationService
    GetPlayerPed, GetEntityCoords, vector3 = originalGetPlayerPed, originalGetEntityCoords, originalVector3
end)

for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        passed = passed + 1
        print('  PASS  ' .. t.name)
    else
        table.insert(failures, { name = t.name, err = err })
        print('  FAIL  ' .. t.name .. '\n        ' .. tostring(err))
    end
end

print(('\n%d passed, %d failed'):format(passed, #failures))
os.exit(#failures > 0 and 1 or 0)
