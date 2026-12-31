--- Unit tests for the single-ID InteractionService contract.
--- Run from the repository root: lua5.4 tests/interaction_service_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')

local function uuid(n)
    return ('018f3e27-3b4c-7abc-8def-%012x'):format(n)
end

local nextUuid = 1
_G.UUID = {
    generate = function()
        local value = uuid(nextUuid)
        nextUuid = nextUuid + 1
        return value
    end,
    isValid = function(value)
        return type(value) == 'string'
            and value:match('^[0-9a-f]+%-[0-9a-f]+%-[0-9a-f]+%-[0-9a-f]+%-[0-9a-f]+$') ~= nil
            and value:sub(15, 15) == '7'
    end,
}

local clientEvents, localEvents = {}, {}
_G.Obelisk = _G.Obelisk or {}
_G.Obelisk.emitClient = function(eventName, recipient, payload)
    clientEvents[#clientEvents + 1] = { name = eventName, recipient = recipient, payload = payload }
end
_G.Obelisk.onClient = function() end
_G.Obelisk.on = function(eventName, callback) localEvents[eventName] = callback end

dofile(ROOT .. '/core/server/Services/InteractionService.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(actual, expected, msg)
    if actual ~= expected then
        error((msg or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end

local function withFreshState(fn)
    InteractionService.registry = {}
    clientEvents = {}
    _G.GetPlayerPed = function() return 1 end
    _G.GetEntityCoords = function() return { x = 0, y = 0, z = 0 } end
    _G.vector3 = function(x, y, z)
        return setmetatable({ x = x, y = y, z = z }, {
            __sub = function(a, b) return vector3(a.x - b.x, a.y - b.y, a.z - b.z) end,
            __len = function(v) return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) end,
        })
    end
    fn()
end

test('create: temporary UUID is the returned, registered, and client-visible ID', function()
    withFreshState(function()
        local interaction = InteractionService.create({ x = 1, y = 2, z = 3 })
        eq(UUID.isValid(interaction.id), true)
        eq(InteractionService.findById(interaction.id), interaction)
        eq(InteractionService.registry[interaction.id], interaction)
        eq(clientEvents[#clientEvents].payload.id, interaction.id)
        eq(clientEvents[#clientEvents].payload.persisted, nil)
    end)
end)

test('create: supplied persistent UUID is used directly and searchable', function()
    withFreshState(function()
        local id = uuid(99)
        local interaction = InteractionService.create({ id = id, x = 1, y = 2, z = 3 })
        eq(interaction.id, id)
        eq(interaction.persisted, true)
        eq(InteractionService.findById(id), interaction)
        eq(clientEvents[#clientEvents].payload.id, id)
        eq(clientEvents[#clientEvents].payload.persisted, nil)
    end)
end)

test('findAllById: returns only matches in requested order', function()
    withFreshState(function()
        local first = InteractionService.create({ id = uuid(101), x = 0, y = 0, z = 0 })
        local second = InteractionService.create({ id = uuid(102), x = 0, y = 0, z = 0 })
        local found = InteractionService.findAllById(second.id, uuid(103), first.id)
        eq(#found, 2)
        eq(found[1], second)
        eq(found[2], first)
    end)
end)

test('update and remove: mutate and remove the same ID without changing its identity', function()
    withFreshState(function()
        local id = uuid(111)
        local interaction = InteractionService.create({ id = id, x = 0, y = 0, z = 0 })
        local updated = InteractionService.update(id, { label = 'Updated', id = uuid(112), persisted = false })
        eq(updated, interaction)
        eq(updated.id, id)
        eq(updated.persisted, true)
        eq(updated.label, 'Updated')
        eq(clientEvents[#clientEvents].name, 'core:server:interaction-update')
        eq(InteractionService.remove(id), true)
        eq(InteractionService.findById(id), nil)
        eq(clientEvents[#clientEvents].name, 'core:server:interaction-remove')
        eq(clientEvents[#clientEvents].payload, id)
        eq(InteractionService.remove(id), false)
    end)
end)

test('create and lookup reject invalid IDs', function()
    withFreshState(function()
        eq(InteractionService.create({ id = 42, x = 0, y = 0, z = 0 }), nil)
        eq(InteractionService.create({ id = false, x = 0, y = 0, z = 0 }), nil)
        eq(InteractionService.findById('not-an-id'), nil)
        eq(InteractionService.update('not-an-id', { label = 'Ignored' }), nil)
        eq(InteractionService.remove('not-an-id'), false)
    end)
end)

test('register and unregister remain aliases for temporary interactions', function()
    withFreshState(function()
        local id = InteractionService.register({ x = 0, y = 0, z = 0 })
        eq(UUID.isValid(id), true)
        eq(InteractionService.get(id).id, id)
        eq(InteractionService.unregister(id), true)
        eq(InteractionService.get(id), nil)
    end)
end)

test('availability changes refresh matching interactions and preserve hook-only entries', function()
    withFreshState(function()
        local available = true
        _G.ActionService = {
            isAvailable = function(actionId) return actionId == 'toggle' and available end,
            resolve = function(actionId)
                if actionId == 'toggle' then return { name = 'toggle' } end
            end,
        }
        local live = InteractionService.create({ x = 0, y = 0, z = 0, action = 'toggle' })
        local other = InteractionService.create({ x = 0, y = 0, z = 0, action = 'other' })
        local hookOnly = InteractionService.create({ x = 0, y = 0, z = 0 })

        available = false
        localEvents['core:server:action-availability-changed']('toggle')
        eq(clientEvents[#clientEvents].name, 'core:server:interaction-update')
        eq(clientEvents[#clientEvents].payload.id, live.id)
        eq(clientEvents[#clientEvents].payload.actionAvailable, false)
        eq(InteractionService.getNearby(0, 0, 0)[1], hookOnly)
        eq(other.id == live.id, false)
    end)
end)

test('availability changes refresh an interaction configured with persisted action_id', function()
    withFreshState(function()
        local actionId = uuid(191)
        _G.ActionService = { isAvailable = function() return false end }
        local interaction = InteractionService.create({ x = 0, y = 0, z = 0, action_id = actionId })
        eq(interaction.action, actionId)
        localEvents['core:server:action-availability-changed']('sample:action', false, actionId)
        eq(clientEvents[#clientEvents].name, 'core:server:interaction-update')
        eq(clientEvents[#clientEvents].payload.id, interaction.id)
        eq(clientEvents[#clientEvents].payload.actionAvailable, false)
    end)
end)

test('use: checks policy by persisted interaction UUID and skips policy for temporary UUIDs', function()
    withFreshState(function()
        local checkedIds, hooks = {}, 0
        _G.PolicyService = { check = function(_, resourceType, resourceId, callback)
            eq(resourceType, 'interaction')
            checkedIds[#checkedIds + 1] = resourceId
            callback(true)
        end }
        _G.NotificationService = { notify = function() end }
        _G.ActionService = {
            isAvailable = function() return true end,
            execute = function() return true end,
        }
        _G.Hooks = { runHook = function() hooks = hooks + 1 end }

        local persisted = InteractionService.create({ id = uuid(201), x = 0, y = 0, z = 0, action = 'secured' })
        local temporary = InteractionService.create({ x = 0, y = 0, z = 0, action = 'dynamic' })
        local player = { getSource = function() return 7 end }
        InteractionService.use(player, persisted.id)
        InteractionService.use(player, temporary.id)
        eq(#checkedIds, 1)
        eq(checkedIds[1], persisted.id)
        eq(hooks, 2)
    end)
end)

test('use: rejects unavailable actions and still runs hook-only interactions', function()
    withFreshState(function()
        local executed, hooks = 0, 0
        _G.ActionService = {
            isAvailable = function(actionId) return actionId ~= 'stale' end,
            execute = function() executed = executed + 1; return true end,
        }
        _G.Hooks = { runHook = function() hooks = hooks + 1 end }
        local stale = InteractionService.create({ x = 0, y = 0, z = 0, action = 'stale' })
        local hookOnly = InteractionService.create({ x = 0, y = 0, z = 0 })
        local player = { getSource = function() return 7 end }
        InteractionService.use(player, stale.id)
        eq(executed, 0)
        eq(hooks, 0)
        InteractionService.use(player, hookOnly.id)
        eq(executed, 0)
        eq(hooks, 1)
    end)
end)

test('client: hides unavailable action interactions but keeps available and actionless entries', function()
    local serverService = InteractionService
    local oldCreateThread, oldOnServer = Citizen.CreateThread, Obelisk.onServer
    Citizen.CreateThread = function() end
    Obelisk.onServer = function() end
    _G.PlayerPedId = function() return 1 end
    _G.GetEntityCoords = function() return vector3(0, 0, 0) end
    _G.vector3 = function(x, y, z)
        return setmetatable({ x = x, y = y, z = z }, {
            __sub = function(a, b) return vector3(a.x - b.x, a.y - b.y, a.z - b.z) end,
            __len = function(v) return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) end,
        })
    end

    dofile(ROOT .. '/core/client/Services/InteractionService.lua')
    InteractionService.interactions = {
        [uuid(301)] = { id = uuid(301), x = 0, y = 0, z = 0, range = 2, enabled = true, action = 'stale', actionAvailable = false },
        [uuid(302)] = { id = uuid(302), x = 0, y = 0, z = 0, range = 2, enabled = true, action = 'live', actionAvailable = true },
        [uuid(303)] = { id = uuid(303), x = 0, y = 0, z = 0, range = 2, enabled = true },
        [uuid(304)] = { id = uuid(304), x = 0, y = 0, z = 0, range = 2, enabled = false, actionAvailable = true },
    }
    InteractionService.updateNearby()
    eq(#InteractionService.nearbyInteractions, 2)
    eq(InteractionService.nearbyInteractions[1].interaction.id == uuid(301), false)
    InteractionService = serverService
    Citizen.CreateThread, Obelisk.onServer = oldCreateThread, oldOnServer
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
