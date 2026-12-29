--- PlayerService - server-side registry of Player objects, one per connected
--- source, keyed by source, created on playerJoining and removed on
--- playerDropped. See docs/superpowers/specs/2026-08-15-player-obelisk-foundation-design.md.
PlayerService = {}
PlayerService.registry = {} -- source(number) -> Player

local Player = {}
Player.__index = Player

local LOCALE_KVP_PREFIX = 'obelisk:locale:'

local function localeKvpKey(player)
    local license = player:getIdentifier('license')
    if type(license) ~= 'string' or license == '' then return nil end
    return LOCALE_KVP_PREFIX .. license
end

local IDENTIFIER_TYPES = { 'license', 'discord', 'steam', 'fivem', 'ip' }

function Player.new(source)
    local identifiers = {}
    for _, t in ipairs(IDENTIFIER_TYPES) do
        identifiers[t] = GetPlayerIdentifierByType(source, t)
    end
    return setmetatable({
        source = source,
        name = GetPlayerName(source),
        identifiers = identifiers,
        locale = nil,
        account = nil,   -- set by the Account-link follow-up spec
        character = nil, -- set by the Character-link follow-up spec
    }, Player)
end

--- @return number the raw FXServer connection id
function Player:getSource()
    return self.source
end

--- @param identifierType string one of 'license', 'discord', 'steam', 'fivem', 'ip'
--- @return string|nil
function Player:getIdentifier(identifierType)
    return self.identifiers[identifierType]
end

--- Return this player's explicit locale, without server/default fallback.
function Player:getLocale()
    local key = localeKvpKey(self)
    if key then
        return Translations.normalizeLocale(GetResourceKvpString(key))
    end
    return self.locale
end

--- Return the explicit locale, server locale, or English in that order.
function Player:getEffectiveLocale()
    return self:getLocale() or Translations.getServerLocale() or 'en'
end

--- Persist an account locale by stable license identifier; nil clears it.
function Player:setLocale(locale)
    if locale ~= nil then
        locale = Translations.normalizeLocale(locale)
        if not locale then return false, 'invalid_locale' end
    end

    local key = localeKvpKey(self)
    if key then
        if locale then
            SetResourceKvp(key, locale)
        else
            DeleteResourceKvp(key)
        end
    else
        self.locale = locale
    end

    if TranslationsService then
        TranslationsService.syncPlayer(self)
    end
    return true
end

--- Translate in this player's effective locale without ambient player context.
function Player:_(key, params)
    return Translations._(key, params, self:getEffectiveLocale())
end

--- @return string
function Player:getName()
    return self.name
end

--- @param data table notification payload, see NotificationService
function Player:notify(data)
    NotificationService.notify(self, data)
end

--- @param event string
function Player:emit(event, ...)
    Obelisk.emitClient(event, self, ...)
end

--- @param source number
--- @return Player|nil
function PlayerService.get(source)
    return PlayerService.registry[source]
end

--- @param player Player
--- @return vector3|nil coords, number|nil ped, number|nil source
function PlayerService.getPosition(player)
    if not player or type(player.getSource) ~= 'function' then return nil end
    local source = player:getSource()
    if PlayerService.get(source) ~= player then return nil end
    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return nil end
    return GetEntityCoords(ped), ped, source
end

--- @param coords vector3
--- @param target table {x, y, z}
--- @param maxDistance number
--- @return boolean
function PlayerService.isWithinDistance(coords, target, maxDistance)
    local dx, dy, dz = coords.x - target.x, coords.y - target.y, coords.z - target.z
    return maxDistance >= 0 and dx * dx + dy * dy + dz * dz <= maxDistance * maxDistance
end

Obelisk.on('playerJoining', function()
    local source = source
    PlayerService.registry[source] = Player.new(source)
    SpawnManagerService.markConnecting(PlayerService.registry[source])
    print('[PlayerService] Player ' .. source .. ' joined')
end)

Obelisk.on('playerDropped', function()
    SecureEventService.endSession(source)
    print('[PlayerService] Player ' .. source .. ' left')
    PlayerService.registry[source] = nil
end)

return PlayerService
