--- Unit tests for the server-side KeybindService's resolution model.
--- Run from the repository root:  lua5.4 tests/keybind_service_spec.lua
local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')
_G.Obelisk = _G.Obelisk or {
    on = function(eventName, callback) AddEventHandler(eventName, callback) end,
    onServer = function() end,
    onClient = function() end,
    emitClient = function() end,
    emit = function() end,
}
_G.Obelisk.emit = _G.Obelisk.emit or function() end

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end
local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format('%s\n     expected: %s\n     actual:   %s',
            msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
    end
end

--- Fresh ActionService and KeybindService with an in-memory preference
--- stub, plus one pre-registered action carrying a default_key.
local function freshServices(tables)
    _G.Database = { isReady = function() return false end }
    dofile(ROOT .. '/core/server/Services/ActionService.lua')
    local function preferenceKey(scope, ownerId, key)
        return scope .. ':' .. tostring(ownerId) .. ':' .. key
    end
    PreferenceService = {
        get = function(scope, ownerId, key)
            return tables[preferenceKey(scope, ownerId, key)]
        end,
        set = function(scope, ownerId, key, value)
            tables[preferenceKey(scope, ownerId, key)] = value
        end,
        clear = function(scope, ownerId, key)
            tables[preferenceKey(scope, ownerId, key)] = nil
        end,
    }
    local KeybindService = dofile(ROOT .. '/core/server/Services/KeybindService.lua')

    ActionService.register('vehicle:seatbelt', function() end, {label = 'Seatbelt', default_key = 'B'})
    ActionService.register('interaction:point', function() end, {label = 'Point', default_key = 'B'})
    ActionService.register('phone:toggle-dock', function() end, {label = 'Toggle phone dock'})

    return KeybindService
end

test('resolve: returns the action default when no override exists', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    eq(KeybindService.resolve('vehicle:seatbelt', nil, nil), 'B')
end)

test('resolve: returns nil for an action with no default and no override', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    eq(KeybindService.resolve('phone:toggle-dock', nil, nil), nil)
end)

test('resolve: account override beats the default', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    KeybindService.setOverride('account', '018f3e27-3b4c-7abc-8def-000000000001', 'vehicle:seatbelt', 'J')
    eq(KeybindService.resolve('vehicle:seatbelt', '018f3e27-3b4c-7abc-8def-000000000001', nil), 'J')
end)

test('resolve: character override beats account override', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    local accountId = '018f3e27-3b4c-7abc-8def-000000000001'
    local characterId = '018f3e27-3b4c-7abc-8def-000000000002'
    KeybindService.setOverride('account', accountId, 'vehicle:seatbelt', 'J')
    KeybindService.setOverride('character', characterId, 'vehicle:seatbelt', 'K')
    eq(KeybindService.resolve('vehicle:seatbelt', accountId, characterId), 'K')
end)

test('resolve: nil accountId/characterId still resolves the default (no optional modules installed)', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    eq(KeybindService.resolve('vehicle:seatbelt', nil, nil), 'B')
end)

test('clearOverride: falls resolution back to the tier below', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    local accountId = '018f3e27-3b4c-7abc-8def-000000000001'
    local characterId = '018f3e27-3b4c-7abc-8def-000000000002'
    KeybindService.setOverride('account', accountId, 'vehicle:seatbelt', 'J')
    KeybindService.setOverride('character', characterId, 'vehicle:seatbelt', 'K')

    KeybindService.clearOverride('character', characterId, 'vehicle:seatbelt')
    eq(KeybindService.resolve('vehicle:seatbelt', accountId, characterId), 'J')

    KeybindService.clearOverride('account', accountId, 'vehicle:seatbelt')
    eq(KeybindService.resolve('vehicle:seatbelt', accountId, characterId), 'B')
end)

test('resolveAll: returns every registered action, sharing a key across two actions is not an error', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    local all = KeybindService.resolveAll(nil, nil)
    eq(all['vehicle:seatbelt'], 'B')
    eq(all['interaction:point'], 'B')
    eq(all['phone:toggle-dock'], nil)
end)

test('setOverride: rejects an unknown scope', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    local ok = pcall(KeybindService.setOverride, 'vehicle', '018f3e27-3b4c-7abc-8def-000000000001', 'vehicle:seatbelt', 'J')
    eq(ok, false)
end)

test('resolve and setOverride hide and reject unavailable actions', function()
    local KeybindService = freshServices({})
    ActionService.register('test:unavailable', nil, {label = 'Unavailable', default_key = 'U'})
    eq(KeybindService.resolve('test:unavailable', nil, nil), nil)
    eq(pcall(KeybindService.setOverride, 'account', '018f3e27-3b4c-7abc-8def-000000000001', 'test:unavailable', 'U'), false)
end)

test('handlePress only forwards the interaction UUID for the core interaction action', function()
    local KeybindService = freshServices({})
    ActionService.register('use_interaction', function() end, {})
    local originalExecute = ActionService.execute
    local receivedAction, receivedData
    ActionService.execute = function(_, actionId, data)
        receivedAction, receivedData = actionId, data
    end

    local ok, err = pcall(function()
        KeybindService.handlePress({}, 'vehicle:seatbelt', { interactionId = 'spoofed', extra = true })
        eq(receivedAction, 'vehicle:seatbelt')
        eq(receivedData.interactionId, nil)
        eq(receivedData.extra, nil)

        KeybindService.handlePress({}, 'use_interaction', {
            interactionId = '018f3e27-3b4c-7abc-8def-000000000001', extra = true,
        })
        eq(receivedAction, 'use_interaction')
        eq(receivedData.interactionId, '018f3e27-3b4c-7abc-8def-000000000001')
        eq(receivedData.extra, nil)
    end)
    ActionService.execute = originalExecute
    if not ok then error(err) end
end)

print('Running KeybindService unit tests\n')
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        passed = passed + 1
        print('  ok   - ' .. t.name)
    else
        failures[#failures + 1] = t.name
        print('  FAIL - ' .. t.name)
        print('         ' .. tostring(err):gsub('\n', '\n         '))
    end
end
print(string.format('\n%d passed, %d failed', passed, #failures))
os.exit(#failures == 0 and 0 or 1)
