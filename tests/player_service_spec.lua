--- Unit tests for core/server/Services/PlayerService.lua.
--- Run from the repository root:  lua5.4 tests/player_service_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format('%s\n     expected: %s\n     actual:   %s',
            msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
    end
end

local function truthy(v, msg)
    if not v then error(msg or 'expected a truthy value', 2) end
end

local localeKvp = {}
_G.GetResourceKvpString = function(key) return localeKvp[key] end
_G.SetResourceKvp = function(key, value) localeKvp[key] = value end
_G.DeleteResourceKvp = function(key) localeKvp[key] = nil end

local function freshPlayerService()
    localeKvp = {}
    _G.IsDuplicityVersion = function() return true end
    _G.Obelisk = nil
    _G.PlayerService = nil
    _G.Translations = nil
    dofile(ROOT .. '/core/shared/Translations.lua')
    local syncedPlayers = {}
    _G.TranslationsService = {
        syncPlayer = function(player) syncedPlayers[#syncedPlayers + 1] = player end,
    }
    dofile(ROOT .. '/core/shared/Obelisk.lua')
    -- PlayerService's playerJoining handler calls SpawnManagerService.markConnecting;
    -- stub it since these tests don't assert on SpawnManagerService behavior.
    _G.SpawnManagerService = {
        markConnecting = function(player) end,
    }
    -- No handshake/session should be started. Disconnect clears rate buckets.
    _G.SecureEventService = {
        startSession = function() error('joining must not start a secure session') end,
        endSession = function(source) _G.cleanedSecureSource = source end,
    }
    _G.cleanedSecureSource = nil
    _G.TriggerClientEvent = _G.TriggerClientEvent or function() end
    -- capture the two Obelisk.on registrations PlayerService installs
    local handlers = {}
    local realOn = Obelisk.on
    Obelisk.on = function(name, fn) handlers[name] = fn; realOn(name, fn) end
    Obelisk.onClient = function() error('PlayerService must not register a handshake receiver') end
    dofile(ROOT .. '/core/server/Services/PlayerService.lua')
    return PlayerService, handlers, syncedPlayers
end

test('get: returns nil before playerJoining fires', function()
    local PlayerService = freshPlayerService()
    eq(PlayerService.get(7), nil)
end)

test('getPosition: returns coordinates, ped, and source for the registered player', function()
    local PlayerService, handlers = freshPlayerService()
    _G.GetPlayerPed = function(source) return source + 100 end
    local expectedCoords = { x = 1, y = 2, z = 3 }
    _G.GetEntityCoords = function(ped)
        eq(ped, 107)
        return expectedCoords
    end
    _G.source = 7
    handlers['playerJoining']()
    _G.source = nil

    local player = PlayerService.get(7)
    local coords, ped, source = PlayerService.getPosition(player)
    eq(coords, expectedCoords)
    eq(ped, 107)
    eq(source, 7)

    PlayerService.registry[7] = {}
    eq(PlayerService.getPosition(player), nil, 'stale Player wrappers must not resolve a position')
end)

test('getPosition: rejects a missing ped', function()
    local PlayerService, handlers = freshPlayerService()
    _G.GetPlayerPed = function() return 0 end
    _G.GetEntityCoords = function() error('coordinates must not be requested for ped 0') end
    _G.source = 8
    handlers['playerJoining']()
    _G.source = nil

    eq(PlayerService.getPosition(PlayerService.get(8)), nil)
end)

test('isWithinDistance: checks an inclusive three-dimensional radius', function()
    local PlayerService = freshPlayerService()
    local origin = { x = 0, y = 0, z = 0 }
    eq(PlayerService.isWithinDistance(origin, { x = 3, y = 4, z = 0 }, 5), true)
    eq(PlayerService.isWithinDistance(origin, { x = 3.01, y = 4, z = 0 }, 5), false)
    eq(PlayerService.isWithinDistance(origin, { x = 0, y = 0, z = 0 }, -1), false)
end)

test('playerJoining: creates a Player with source, name, identifiers', function()
    local PlayerService, handlers = freshPlayerService()
    _G.source = 7
    handlers['playerJoining']()
    _G.source = nil

    local player = PlayerService.get(7)
    truthy(player ~= nil, 'expected a Player to exist after playerJoining')
    eq(player:getSource(), 7)
    eq(player:getName(), 'Player7')
    eq(player:getIdentifier('license'), 'license:fake-7')
end)

test('playerDropped: removes the Player', function()
    local PlayerService, handlers = freshPlayerService()
    _G.source = 7
    handlers['playerJoining']()
    handlers['playerDropped']()
    _G.source = nil

    eq(PlayerService.get(7), nil)
    eq(_G.cleanedSecureSource, 7, 'disconnect must clear secure event rate buckets')
end)

test('Player:emit forwards to Obelisk.emitClient with self as the player', function()
    local PlayerService, handlers = freshPlayerService()
    _G.source = 3
    handlers['playerJoining']()
    _G.source = nil

    local captured
    _G.TriggerClientEvent = function(name, target, ...) captured = {name, target, ...} end
    local player = PlayerService.get(3)
    player:emit('foo:bar', 'x')
    eq(captured[1], 'foo:bar')
    eq(captured[2], 3)
    eq(captured[3], 'x')
end)

test('Player locale persists by stable license and nil clears to server default', function()
    local PlayerService, handlers, syncedPlayers = freshPlayerService()
    _G.source = 7
    handlers['playerJoining']()
    _G.source = nil

    local player = PlayerService.get(7)
    eq(player:getLocale(), nil)
    eq(player:getEffectiveLocale(), 'en')
    eq(player:setLocale('fr_CA'), true)
    eq(player:getLocale(), 'fr-ca')
    eq(localeKvp['obelisk:locale:license:fake-7'], 'fr-ca')
    eq(syncedPlayers[1], player)

    _G.source = 7
    handlers['playerDropped']()
    handlers['playerJoining']()
    _G.source = nil
    local reconnected = PlayerService.get(7)
    eq(reconnected:getLocale(), 'fr-ca', 'locale survives player/session recreation')

    Translations.serverLocale = 'de'
    eq(reconnected:setLocale(nil), true)
    eq(reconnected:getLocale(), nil)
    eq(localeKvp['obelisk:locale:license:fake-7'], nil)
    eq(reconnected:getEffectiveLocale(), 'de')
    eq(syncedPlayers[2], reconnected)

    Translations.serverLocale = nil
    eq(reconnected:getEffectiveLocale(), 'en')
    eq(reconnected:setLocale('not a locale'), false)
end)

--------------------------------------------------------------------------------
-- Runner
--------------------------------------------------------------------------------
print('Running PlayerService unit tests\n')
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
