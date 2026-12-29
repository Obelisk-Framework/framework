--- Unit tests for InteractionService DB-id tracking and use-hook behavior.
--- Run from the repository root:  lua5.4 tests/interaction_service_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/shared/Utils/Math.lua')

-- InteractionService only needs Obelisk.emitClient (broadcast on
-- register/unregister/update) to load and run -- no ORM/DB dependency in
-- this file at all, so no need to load the ORM stack here.
_G.Obelisk = _G.Obelisk or {}
_G.Obelisk.emitClient = function() end
_G.Obelisk.onClient = function() end

local activePlayers, positionsByPed = {}, {}
local pedsBySource = {}
_G.GetPlayerPed = function(source) return pedsBySource[source] or source + 1000 end
_G.GetEntityCoords = function(ped) return positionsByPed[ped] end
_G.PlayerService = {
    get = function(source) return activePlayers[source] end,
    getPosition = function(player)
        if not player or activePlayers[player:getSource()] ~= player then return nil end
        local source = player:getSource()
        local ped = GetPlayerPed(source)
        if not ped or ped == 0 then return nil end
        return GetEntityCoords(ped), ped, source
    end,
}
_G.PolicyService = {
    checkSync = function() return true end,
    check = function(_, _, _, callback) callback(true) end,
}
_G.ActionService = { execute = function() end }
_G.NotificationService = { notify = function() end }
_G.Hooks = { runHook = function() end }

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
    activePlayers, positionsByPed = {}, {}
    pedsBySource = {}
    InteractionService.setAccessContextResolver(nil)
    PolicyService = {
        checkSync = function() return true end,
        check = function(_, _, _, callback) callback(true) end,
    }
    ActionService = { execute = function() end }
    NotificationService = { notify = function() end }
    Hooks = { runHook = function() end }
    fn()
end

local function playerAt(source, x, y, z)
    local player = { getSource = function() return source end }
    activePlayers[source] = player
    positionsByPed[source + 1000] = { x = x, y = y, z = z }
    return player
end

test('registerFromDb: tracks the mapping and tags the registry entry', function()
    withFreshState(function()
        local liveId = InteractionService.registerFromDb(42, { x = 1, y = 2, z = 3, label = 'Pump' })
        eq(InteractionService.registry[liveId].dbInteractionId, 42)
        eq(#InteractionService.byDbId[42], 1)
        eq(InteractionService.byDbId[42][1], liveId)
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

test('getNearby: honors enabled state and inclusive range overrides', function()
    withFreshState(function()
        local onBoundary = InteractionService.register({ x = 3, y = 4, z = 0, range = 1 })
        local outside = InteractionService.register({ x = 3.01, y = 4, z = 0, range = 10 })
        local disabled = InteractionService.register({ x = 0, y = 0, z = 0, range = 10 })
        InteractionService.setEnabled(disabled, false)

        local nearby = InteractionService.getNearby(0, 0, 0, 5)
        eq(#nearby, 1)
        eq(nearby[1].id, onBoundary)
        eq(nearby[1].id ~= outside, true)
    end)
end)

test('authorize: matches a nearby live action and numeric target ids canonically', function()
    withFreshState(function()
        local player = playerAt(7, 0, 0, 0)
        local liveId = InteractionService.registerFromDb(42, {
            x = 1, y = 0, z = 0, action = 'shop:open', options = { shopId = 12 },
        })
        local checks = {}
        PolicyService.checkSync = function(_, resourceType, resourceId, recheck)
            checks[#checks + 1] = { resourceType, resourceId, recheck }
            return true
        end

        local allowed, interaction = InteractionService.authorize(player, 'shop:open', 'shopId', '12')
        eq(allowed, true)
        eq(interaction, InteractionService.registry[liveId])
        eq(#checks, 2)
        eq(checks[1][1], 'action')
        eq(checks[1][2], 'shop:open')
        eq(checks[1][3], true)
        eq(checks[2][1], 'interaction')
        eq(checks[2][2], 42)
        eq(checks[2][3], true)
    end)
end)

test('authorize: chooses the nearest matching interaction and can narrow by live id', function()
    withFreshState(function()
        local player = playerAt(8, 0, 0, 0)
        local farther = InteractionService.register({ x = 2, y = 0, z = 0, action = 'shop:open' })
        local nearer = InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        local allowed, interaction = InteractionService.authorize(player, 'shop:open')
        eq(allowed, true)
        eq(interaction.id, nearer)

        allowed, interaction = InteractionService.authorize(player, 'shop:open', nil, nil, tostring(farther))
        eq(allowed, true)
        eq(interaction.id, farther)
    end)
end)

test('authorize: rejects invalid target values, mismatches, disabled and distant entries', function()
    withFreshState(function()
        local player = playerAt(9, 0, 0, 0)
        local liveId = InteractionService.register({
            x = 1, y = 0, z = 0, action = 'shop:open', options = { shopId = 12 },
        })

        local allowed = InteractionService.authorize(player, 'shop:open', 'shopId', { id = 12 })
        eq(allowed, false)
        allowed = InteractionService.authorize(player, 'shop:open', 'shopId', 13)
        eq(allowed, false)
        allowed = InteractionService.authorize(player, 'shop:open', nil, nil, {})
        eq(allowed, false)

        InteractionService.setEnabled(liveId, false)
        allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)

        InteractionService.setEnabled(liveId, true)
        positionsByPed[1009] = { x = 20, y = 0, z = 0 }
        allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
    end)
end)

test('authorize: keeps the default interaction range and one-unit tolerance', function()
    withFreshState(function()
        local player = playerAt(16, 0, 0, 0)
        InteractionService.register({ x = 0, y = 0, z = 0, action = 'shop:open' })

        positionsByPed[1016] = { x = 3, y = 0, z = 0 }
        local allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, true)

        positionsByPed[1016] = { x = 3.01, y = 0, z = 0 }
        allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
    end)
end)

test('authorize: requires the active player and rechecks the live entry after policies', function()
    withFreshState(function()
        local player = playerAt(10, 0, 0, 0)
        local liveId = InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        activePlayers[10] = nil
        local allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)

        activePlayers[10] = player
        PolicyService.checkSync = function(_, resourceType)
            if resourceType == 'action' then InteractionService.unregister(liveId) end
            return true
        end
        allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
    end)
end)

test('authorize: works when no access context resolver is registered', function()
    withFreshState(function()
        CharacterService = nil
        local player = playerAt(17, 0, 0, 0)
        InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        local allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, true)
    end)
end)

test('authorize: rejects a changed active character or ped after policy checks yield', function()
    withFreshState(function()
        local player = playerAt(13, 0, 0, 0)
        local accessContexts = { [13] = 100 }
        InteractionService.setAccessContextResolver(function(currentPlayer)
            return accessContexts[currentPlayer:getSource()]
        end)
        local liveId = InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        PolicyService.checkSync = function(_, resourceType)
            if resourceType == 'action' then accessContexts[13] = 101 end
            return true
        end
        local allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
        eq(InteractionService.registry[liveId] ~= nil, true)

        accessContexts[13] = 100
        PolicyService.checkSync = function(_, resourceType)
            if resourceType == 'action' then
                pedsBySource[13] = 1300
                positionsByPed[1300] = { x = 0, y = 0, z = 0 }
            end
            return true
        end
        allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
    end)
end)

test('authorize: denies action and persisted interaction policy failures', function()
    withFreshState(function()
        local player = playerAt(12, 0, 0, 0)
        InteractionService.registerFromDb(42, {
            x = 1, y = 0, z = 0, action = 'shop:open',
        })
        PolicyService.checkSync = function(_, resourceType)
            if resourceType == 'action' then return false, 'action denied' end
            return true
        end
        local allowed, reason = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
        eq(reason, 'action denied')

        PolicyService.checkSync = function(_, resourceType)
            if resourceType == 'interaction' then return false, 'interaction denied' end
            return true
        end
        allowed, reason = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
        eq(reason, 'interaction denied')
    end)
end)

test('use: checks the persisted interaction id once before handing action to ActionService', function()
    withFreshState(function()
        local player = playerAt(11, 0, 0, 0)
        local liveId = InteractionService.registerFromDb(42, {
            x = 1, y = 0, z = 0, action = 'shop:open',
        })
        local checkedId, syncChecks, actionCount, hookCount = nil, 0, 0, 0
        PolicyService.check = function(_, resourceType, resourceId, callback)
            eq(resourceType, 'interaction')
            checkedId = resourceId
            callback(true)
        end
        PolicyService.checkSync = function() syncChecks = syncChecks + 1; return true end
        ActionService.execute = function() actionCount = actionCount + 1 end
        Hooks.runHook = function() hookCount = hookCount + 1 end

        InteractionService.use(player, liveId)
        eq(checkedId, 42)
        eq(syncChecks, 0)
        eq(actionCount, 1)
        eq(hookCount, 1)
    end)
end)

test('use: denies a failed interaction policy without executing the action or hook', function()
    withFreshState(function()
        local player = playerAt(14, 0, 0, 0)
        local liveId = InteractionService.registerFromDb(43, {
            x = 1, y = 0, z = 0, action = 'shop:open',
        })
        local notification, actionCount, hookCount = nil, 0, 0
        PolicyService.check = function(_, resourceType, resourceId, callback)
            eq(resourceType, 'interaction')
            eq(resourceId, 43)
            callback(false, 'permission denied')
        end
        NotificationService.notify = function(notifiedPlayer, data)
            eq(notifiedPlayer, player)
            notification = data
        end
        ActionService.execute = function() actionCount = actionCount + 1 end
        Hooks.runHook = function() hookCount = hookCount + 1 end

        InteractionService.use(player, liveId)
        eq(notification.type, 'error')
        eq(notification.description, 'permission denied')
        eq(actionCount, 0)
        eq(hookCount, 0)
    end)
end)

test('use: rejects an interaction changed while policy check is pending', function()
    local cases = {
        {
            name = 'unregistered',
            mutate = function(liveId) InteractionService.unregister(liveId) end,
        },
        {
            name = 'disabled',
            mutate = function(liveId) InteractionService.setEnabled(liveId, false) end,
        },
        {
            name = 'player moved out of range',
            mutate = function() positionsByPed[1015] = { x = 20, y = 0, z = 0 } end,
        },
    }

    for _, case in ipairs(cases) do
        withFreshState(function()
            local player = playerAt(15, 0, 0, 0)
            local liveId = InteractionService.registerFromDb(44, {
                x = 1, y = 0, z = 0, action = 'shop:open',
            })
            local finishUse, actionCount, hookCount = nil, 0, 0
            PolicyService.check = function(_, _, _, callback) finishUse = callback end
            ActionService.execute = function() actionCount = actionCount + 1 end
            Hooks.runHook = function() hookCount = hookCount + 1 end

            InteractionService.use(player, liveId)
            eq(actionCount, 0, case.name .. ': action ran before policy callback')
            eq(hookCount, 0, case.name .. ': hook ran before policy callback')

            case.mutate(liveId)
            finishUse(true)
            eq(actionCount, 0, case.name .. ': stale interaction dispatched action')
            eq(hookCount, 0, case.name .. ': stale interaction dispatched hook')
        end)
    end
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
