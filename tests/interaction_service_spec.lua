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
local clientHandlers = {}
_G.Obelisk.onClient = function(name, handler) clientHandlers[name] = handler end

local activePlayers, positionsByPed = {}, {}
local pedsBySource = {}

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
    GetPlayerPed = function(source) return pedsBySource[source] or source + 1000 end
    GetEntityCoords = function(ped) return positionsByPed[ped] end
    PolicyService = {
        check = function(_, _, _, callback)
            if callback then callback(true) end
            return true
        end,
    }
    ActionService = { execute = function() end }
    NotificationService = { notify = function() end }
    Hooks = { runHook = function() end }
    fn()
end

local function playerAt(source, x, y, z)
    local player = {
        getSource = function() return source end,
        _ = function(_, key) return key end,
    }
    function player:getPosition()
        if activePlayers[source] ~= self then return nil end
        local ped = GetPlayerPed(source)
        if not ped or ped == 0 then return nil end
        return GetEntityCoords(ped), ped
    end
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

test('load: restores enabled rows with loaded handlers and stored data only', function()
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

        eq(InteractionService.load(), 1)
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

        eq(InteractionService.load(), 0, 'repeated restoration must not duplicate live rows')
        eq(#InteractionService.byDbId[11], 1)
        Interaction, ActionService = previousInteraction, previousActionService
    end)
end)

test('load: skips rows already registered by a plugin', function()
    withFreshState(function()
        local previousInteraction, previousActionService = Interaction, ActionService
        Interaction = { all = function() return {
            { id = 15, x = 1, y = 2, z = 3, action_id = 'test:open', enabled = 1 },
        } end }
        ActionService = { exists = function() return true end }
        local existingId = InteractionService.registerFromDb(15, { x = 1, y = 2, z = 3, action = 'test:plugin' })

        eq(InteractionService.load(), 0)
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

test('getNearby: honors enabled state and inclusive range overrides', function()
    withFreshState(function()
        local onBoundary = InteractionService.register({ x = 3, y = 4, z = 0, range = 1 })
        InteractionService.register({ x = 3.01, y = 4, z = 0, range = 10 })
        local disabled = InteractionService.register({ x = 0, y = 0, z = 0, range = 10 })
        InteractionService.setEnabled(disabled, false)

        local nearby = InteractionService.getNearby(0, 0, 0, 5)
        eq(#nearby, 1)
        eq(nearby[1].id, onBoundary)
    end)
end)

test('authorize: matches a nearby live action and numeric target ids canonically', function()
    withFreshState(function()
        local player = playerAt(7, 0, 0, 0)
        local liveId = InteractionService.registerFromDb(42, {
            x = 1, y = 0, z = 0, action = 'shop:open', options = { shopId = 12 },
        })
        local checks = {}
        PolicyService.check = function(_, resourceType, resourceId, callback, options)
            eq(callback, nil)
            eq(options.accessOnly, true)
            checks[#checks + 1] = { resourceType, resourceId }
            return true
        end

        local allowed, interaction = InteractionService.authorize(player, 'shop:open', 'shopId', '12')
        eq(allowed, true)
        eq(interaction, InteractionService.registry[liveId])
        eq(#checks, 2)
        eq(checks[1][1], 'action')
        eq(checks[1][2], 'shop:open')
        eq(checks[2][1], 'interaction')
        eq(checks[2][2], 42)
    end)
end)

test('authorize: chooses the nearest matching interaction', function()
    withFreshState(function()
        local player = playerAt(8, 0, 0, 0)
        InteractionService.register({ x = 2, y = 0, z = 0, action = 'shop:open' })
        local nearer = InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        local allowed, interaction = InteractionService.authorize(player, 'shop:open')
        eq(allowed, true)
        eq(interaction.id, nearer)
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
        eq(InteractionService.authorize(nil, 'shop:open'), false)
        eq(InteractionService.authorize(42, 'shop:open'), false)

        local player = playerAt(10, 0, 0, 0)
        local liveId = InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        activePlayers[10] = nil
        local allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)

        activePlayers[10] = player
        PolicyService.check = function(_, resourceType)
            if resourceType == 'action' then InteractionService.unregister(liveId) end
            return true
        end
        allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
    end)
end)

test('authorize: rejects a changed active character or ped during policy checks', function()
    withFreshState(function()
        local player = playerAt(13, 0, 0, 0)
        local accessContexts = { [13] = 100 }
        InteractionService.setAccessContextResolver(function(currentPlayer)
            return accessContexts[currentPlayer:getSource()]
        end)
        local liveId = InteractionService.register({ x = 1, y = 0, z = 0, action = 'shop:open' })

        PolicyService.check = function(_, resourceType)
            if resourceType == 'action' then accessContexts[13] = 101 end
            return true
        end
        local allowed = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
        eq(InteractionService.registry[liveId] ~= nil, true)

        accessContexts[13] = 100
        PolicyService.check = function(_, resourceType)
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
        PolicyService.check = function(_, resourceType)
            if resourceType == 'action' then return false, 'action denied' end
            return true
        end
        local allowed, reason = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
        eq(reason, 'action denied')

        PolicyService.check = function(_, resourceType)
            if resourceType == 'interaction' then return false, 'interaction denied' end
            return true
        end
        allowed, reason = InteractionService.authorize(player, 'shop:open')
        eq(allowed, false)
        eq(reason, 'interaction denied')
    end)
end)

test('authorize: selector filters all options, chooses the nearest match, and only checks access', function()
    withFreshState(function()
        local player = playerAt(18, 0, 0, 0)
        InteractionService.registerFromDb(61, {
            x = 0.25, y = 0, z = 0, action = 'shop:open',
            options = { shopId = 99, section = 'market' },
        })
        InteractionService.registerFromDb(62, {
            x = 0.5, y = 0, z = 0, action = 'shop:open',
            options = { shopId = 12, section = 'garage' },
        })
        local matching = InteractionService.registerFromDb(63, {
            x = 1, y = 0, z = 0, action = 'shop:open',
            options = { shopId = 12, section = 'market' },
        })

        local policyChecks, actionCalls, hookCalls = {}, 0, 0
        PolicyService.check = function(_, resourceType, resourceId, callback, options)
            eq(callback, nil)
            eq(options.accessOnly, true)
            policyChecks[#policyChecks + 1] = { resourceType, resourceId }
            return true
        end
        ActionService.execute = function() actionCalls = actionCalls + 1 end
        Hooks.runHook = function() hookCalls = hookCalls + 1 end

        local allowed, selected = InteractionService.authorize(player, {
            action = 'shop:open', options = { shopId = '12', section = 'market' },
        })
        eq(allowed, true)
        eq(selected, InteractionService.registry[matching])
        eq(#policyChecks, 2)
        eq(policyChecks[1][1], 'action')
        eq(policyChecks[1][2], 'shop:open')
        eq(policyChecks[2][1], 'interaction')
        eq(policyChecks[2][2], 63)
        eq(actionCalls, 0)
        eq(hookCalls, 0)
        local exactId = InteractionService.byDbId[62][1]
        allowed, selected = InteractionService.authorize(player, { id = exactId })
        eq(allowed, true)
        eq(selected.id, exactId)

        for _, selector in ipairs({
            {},
            { id = exactId, action = 'shop:open' },
            { action = '' },
            { action = 'shop:open', options = false },
            { action = 'shop:open', options = { shopId = {} } },
        }) do
            allowed = InteractionService.authorize(player, selector)
            eq(allowed, false)
        end
        allowed = InteractionService.authorize(player, { id = 999 })
        eq(allowed, false)
    end)
end)

test('use: checks the persisted interaction id once before handing action to ActionService', function()
    withFreshState(function()
        local player = playerAt(11, 0, 0, 0)
        local liveId = InteractionService.registerFromDb(42, {
            x = 1, y = 0, z = 0, action = 'shop:open',
        })
        local checkedId, checkOptions, actionCount, hookCount = nil, nil, 0, 0
        PolicyService.check = function(_, resourceType, resourceId, callback, options)
            eq(resourceType, 'interaction')
            checkedId = resourceId
            checkOptions = options
            callback(true)
            return true
        end
        ActionService.execute = function() actionCount = actionCount + 1; return true end
        Hooks.runHook = function() hookCount = hookCount + 1 end

        InteractionService.use(player, liveId)
        eq(checkedId, 42)
        eq(checkOptions, nil)
        eq(actionCount, 1)
        eq(hookCount, 1)

        InteractionService.use(player, { id = liveId, action = 'shop:open' })
        eq(actionCount, 1)
        clientHandlers['core:client:interaction-use'](player, { action = 'shop:open' })
        eq(actionCount, 1)
        clientHandlers['core:client:interaction-use'](player, liveId)
        eq(actionCount, 2)
        eq(hookCount, 2)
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

test('use: interaction:use runs only after a successful associated action', function()
    withFreshState(function()
        local player = playerAt(12, 0, 0, 0)
        local interactionId = InteractionService.register({x = 0, y = 0, z = 0, action = 'test:open'})
        local hookCalls = 0
        Hooks.runHook = function(name, callback)
            if name == 'interaction:use' then hookCalls = hookCalls + 1 end
            callback({})
        end

        ActionService.execute = function() return false, 'error' end
        InteractionService.use(player, interactionId)
        eq(hookCalls, 0)

        ActionService.execute = function() return true, 'ok' end
        InteractionService.use(player, interactionId)
        eq(hookCalls, 1)
    end)
end)

test('use: interaction without an action still runs interaction:use', function()
    withFreshState(function()
        local player = playerAt(12, 0, 0, 0)
        local interactionId = InteractionService.register({x = 0, y = 0, z = 0})
        local hookCalls = 0
        Hooks.runHook = function(name, callback)
            if name == 'interaction:use' then hookCalls = hookCalls + 1 end
            callback({})
        end

        InteractionService.use(player, interactionId)
        eq(hookCalls, 1)
    end)
end)

test('use: persisted policies use database ids and code-only policies use live ids', function()
    withFreshState(function()
        local player = playerAt(12, 0, 0, 0)
        local checkedId
        PolicyService.check = function(_, resourceType, resourceId, callback)
            eq(resourceType, 'interaction')
            checkedId = resourceId
            callback(true)
        end
        ActionService.execute = function() return true, 'ok' end
        local persistedId = InteractionService.registerFromDb(42, {x = 0, y = 0, z = 0, action = 'test:open'})

        InteractionService.use(player, persistedId)
        eq(checkedId, 42)

        local codeOnlyId = InteractionService.register({x = 0, y = 0, z = 0, action = 'test:open'})
        InteractionService.use(player, codeOnlyId)
        eq(checkedId, codeOnlyId)
    end)
end)

test('use: localizes default denial and preserves custom reason', function()
    withFreshState(function()
        local denialReason, notifications = nil, {}
        PolicyService.check = function(_, _, _, callback) callback(false, denialReason) end
        NotificationService.notify = function(_, notification) notifications[#notifications + 1] = notification end
        InteractionService.registry[1] = {
            id = 1, enabled = true, x = 0, y = 0, z = 0, range = 2, dbInteractionId = 1,
        }

        local player = translatedPlayer('de')
        player.getPosition = function() return { x = 0, y = 0, z = 0 }, player:getSource() + 1000 end
        InteractionService.use(player, 1)
        eq(notifications[1].title, 'Zugriff verweigert')
        eq(notifications[1].description, 'Du kannst diese Interaktion nicht verwenden')

        denialReason = 'You need a key'
        InteractionService.use(player, 1)
        eq(notifications[2].description, 'You need a key')
    end)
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
