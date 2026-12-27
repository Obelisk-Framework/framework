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
}

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end
local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format('%s\n     expected: %s\n     actual:   %s',
            msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
    end
end

--- Fresh ActionService + KeybindService with an optional in-memory preference
--- adapter, and one pre-registered action carrying a default_key.
local function freshServices(withAdapter)
    _G.Database = { isReady = function() return false end }
    dofile(ROOT .. '/core/server/Services/ActionService.lua')
    local KeybindService = dofile(ROOT .. '/core/server/Services/KeybindService.lua')

    if withAdapter ~= false then
        local preferences = {}
        local function storageKey(scope, ownerId, key)
            return scope .. ':' .. tostring(ownerId) .. ':' .. key
        end
        KeybindService.registerPreferenceAdapter({
            resolveIds = function(player)
                return player.accountId, player.characterId
            end,
            get = function(scope, ownerId, key)
                return preferences[storageKey(scope, ownerId, key)]
            end,
            set = function(scope, ownerId, key, value)
                preferences[storageKey(scope, ownerId, key)] = value
            end,
            clear = function(scope, ownerId, key)
                preferences[storageKey(scope, ownerId, key)] = nil
            end,
        })
    end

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
    KeybindService.setOverride('account', 1, 'vehicle:seatbelt', 'J')
    eq(KeybindService.resolve('vehicle:seatbelt', 1, nil), 'J')
end)

test('resolve: character override beats account override', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    KeybindService.setOverride('account', 1, 'vehicle:seatbelt', 'J')
    KeybindService.setOverride('character', 5, 'vehicle:seatbelt', 'K')
    eq(KeybindService.resolve('vehicle:seatbelt', 1, 5), 'K')
end)

test('resolve: nil accountId/characterId still resolves the default', function()
    local KeybindService = freshServices()
    eq(KeybindService.resolve('vehicle:seatbelt', nil, nil), 'B')
end)

test('clearOverride: falls resolution back to the tier below', function()
    local tables = {}
    local KeybindService = freshServices(tables)
    KeybindService.setOverride('account', 1, 'vehicle:seatbelt', 'J')
    KeybindService.setOverride('character', 5, 'vehicle:seatbelt', 'K')

    KeybindService.clearOverride('character', 5, 'vehicle:seatbelt')
    eq(KeybindService.resolve('vehicle:seatbelt', 1, 5), 'J')

    KeybindService.clearOverride('account', 1, 'vehicle:seatbelt')
    eq(KeybindService.resolve('vehicle:seatbelt', 1, 5), 'B')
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
    local KeybindService = freshServices()
    local ok = pcall(KeybindService.setOverride, 'vehicle', 1, 'vehicle:seatbelt', 'J')
    eq(ok, false)
end)

test('syncToClient: identity modules without a preference adapter still use defaults', function()
    local KeybindService = freshServices(false)
    AccountService = { getAccountId = function() error('core must not resolve identities') end }
    CharacterService = { getActiveCharacterId = function() error('core must not resolve identities') end }
    PreferenceService = nil

    local sent
    local player = {
        getSource = function() return 42 end,
        emit = function(_, eventName, payload)
            eq(eventName, 'core:server:keybinds-sync')
            sent = payload
        end,
    }
    KeybindService.syncToClient(player)
    eq(sent['vehicle:seatbelt'], 'B')
end)

test('setOverride and clearOverride report when persistence is unavailable', function()
    local KeybindService = freshServices(false)
    local ok, reason = KeybindService.setOverride('account', 1, 'vehicle:seatbelt', 'J')
    eq(ok, false)
    eq(reason, 'preference adapter is not registered')
    ok, reason = KeybindService.clearOverride('account', 1, 'vehicle:seatbelt')
    eq(ok, false)
    eq(reason, 'preference adapter is not registered')
end)

test('setOverride and clearOverride forward adapter failures', function()
    local KeybindService = freshServices(false)
    KeybindService.registerPreferenceAdapter({
        resolveIds = function() return nil, nil end,
        get = function() return nil end,
        set = function() return false, 'storage unavailable' end,
        clear = function() return false, 'storage unavailable' end,
    })
    local ok, reason = KeybindService.setOverride('account', 1, 'vehicle:seatbelt', 'J')
    eq(ok, false)
    eq(reason, 'storage unavailable')
    ok, reason = KeybindService.clearOverride('account', 1, 'vehicle:seatbelt')
    eq(ok, false)
    eq(reason, 'storage unavailable')
end)

test('registerPreferenceAdapter validates adapter functions and rejects duplicates', function()
    local KeybindService = freshServices(false)
    local ok = pcall(KeybindService.registerPreferenceAdapter, {})
    eq(ok, false)

    KeybindService.registerPreferenceAdapter({
        resolveIds = function() end,
        get = function() end,
        set = function() end,
        clear = function() end,
    })
    ok = pcall(KeybindService.registerPreferenceAdapter, {
        resolveIds = function() end,
        get = function() end,
        set = function() end,
        clear = function() end,
    })
    eq(ok, false)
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
