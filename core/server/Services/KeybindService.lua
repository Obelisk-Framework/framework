--- KeybindService - resolves the key bound to an action via a three-tier
--- model: action-declared default -> account override -> character
--- override. Overrides are supplied by an optional preference adapter; the
--- default lives on `actions.options.default_key`,
--- set by whichever plugin calls ActionService.register. See
--- docs/superpowers/specs/2026-08-13-keybind-layering-design.md.
KeybindService = {}

local VALID_SCOPES = { account = true, character = true }
local preferenceAdapter

--- @class KeybindPreferenceAdapter
--- @field resolveIds fun(player: Player): number|nil, number|nil
--- @field get fun(scope: string, ownerId: number, key: string): any
--- @field set fun(scope: string, ownerId: number, key: string, value: any): boolean|nil, string|nil
--- @field clear fun(scope: string, ownerId: number, key: string): boolean|nil, string|nil
--- Register the optional module that resolves player identity and stores key overrides.
--- @param adapter KeybindPreferenceAdapter
function KeybindService.registerPreferenceAdapter(adapter)
    if type(adapter) ~= 'table' then
        error('KeybindService.registerPreferenceAdapter: adapter must be a table', 2)
    end
    for _, name in ipairs({ 'resolveIds', 'get', 'set', 'clear' }) do
        if type(adapter[name]) ~= 'function' then
            error('KeybindService.registerPreferenceAdapter: adapter.' .. name .. ' must be a function', 2)
        end
    end
    if preferenceAdapter then
        error('KeybindService.registerPreferenceAdapter: an adapter is already registered', 2)
    end
    preferenceAdapter = adapter
end

--- @param actionId string
--- @param accountId number|nil
--- @param characterId number|nil
--- @return string|nil key
function KeybindService.resolve(actionId, accountId, characterId)
    local action = ActionService.get(actionId)
    local key = action and action.options and action.options.default_key or nil

    if preferenceAdapter and accountId then
        local override = preferenceAdapter.get('account', accountId, 'keybind:' .. actionId)
        if override ~= nil then key = override end
    end

    if preferenceAdapter and characterId then
        local override = preferenceAdapter.get('character', characterId, 'keybind:' .. actionId)
        if override ~= nil then key = override end
    end

    return key
end

--- @param accountId number|nil
--- @param characterId number|nil
--- @return table {actionId -> key}
function KeybindService.resolveAll(accountId, characterId)
    local resolved = {}
    for actionId in pairs(ActionService.getAll()) do
        resolved[actionId] = KeybindService.resolve(actionId, accountId, characterId)
    end
    return resolved
end

--- @param scope string 'account'|'character'
--- @param ownerId number
--- @param actionId string
--- @param key string
--- @return boolean success, string|nil reason
function KeybindService.setOverride(scope, ownerId, actionId, key)
    if not VALID_SCOPES[scope] then
        error('KeybindService.setOverride: invalid scope "' .. tostring(scope) .. '"')
    end
    if not preferenceAdapter then
        return false, 'preference adapter is not registered'
    end
    local saved, reason = preferenceAdapter.set(scope, ownerId, 'keybind:' .. actionId, key)
    if saved == false then return false, reason end
    return true
end

--- @param scope string 'account'|'character'
--- @param ownerId number
--- @param actionId string
--- @return boolean success, string|nil reason
function KeybindService.clearOverride(scope, ownerId, actionId)
    if not VALID_SCOPES[scope] then
        error('KeybindService.clearOverride: invalid scope "' .. tostring(scope) .. '"')
    end
    if not preferenceAdapter then
        return false, 'preference adapter is not registered'
    end
    local cleared, reason = preferenceAdapter.clear(scope, ownerId, 'keybind:' .. actionId)
    if cleared == false then return false, reason end
    return true
end

--- Send this player's fully-resolved keybind map to their client.
--- @param player Player
function KeybindService.syncToClient(player)
    local accountId, characterId
    if preferenceAdapter then
        accountId, characterId = preferenceAdapter.resolveIds(player)
    end
    local resolved = KeybindService.resolveAll(accountId, characterId)
    player:emit('core:server:keybinds-sync', resolved)
end

--- Client pressed a key already known (client-side) to map to this action.
--- @param player Player
--- @param actionId string
function KeybindService.handlePress(player, actionId)
    if not ActionService.exists(actionId) then
        print('[KeybindService] Error: Action not found: ' .. tostring(actionId))
        return
    end
    ActionService.execute(player, actionId, {})
end

--- Net event: Client requests keybind sync
Obelisk.onClient('core:client:keybinds-requestSync', function(player)
    KeybindService.syncToClient(player)
end)

--- Net event: Client pressed a keybind
Obelisk.onClient('core:client:keybinds-pressed', function(player, actionId)
    KeybindService.handlePress(player, actionId)
end)

--- On player connect, sync keybinds
Obelisk.on('playerJoining', function()
    local source = source
    SetTimeout(1000, function()
        local player = PlayerService.get(source)
        if player then
            KeybindService.syncToClient(player)
        end
    end)
end)

return KeybindService
