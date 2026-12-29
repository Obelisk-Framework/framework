--- InteractionService - Spatial query system for world interactions
--- Manages interactions with coordinates and range-based queries
InteractionService = {}
InteractionService.registry = {}
InteractionService.nextId = 1
local accessContextResolver

--- Configure an optional opaque context value to revalidate after access checks.
--- The resolver should return a stable value or nil when no context applies.
--- @param resolver function|nil
function InteractionService.setAccessContextResolver(resolver)
    if resolver ~= nil and type(resolver) ~= 'function' then
        error('setAccessContextResolver expects a function or nil', 2)
    end
    accessContextResolver = resolver
end

local function getAccessContext(player)
    if not accessContextResolver then return nil end
    return accessContextResolver(player)
end

--- dbInteractionId -> array of live registry ids. Lets a persisted
--- `interactions` DB row be found and mutated/removed live, without a
--- server restart. One DB row can back more than one live registration
--- (e.g. oblsk_shop's registerAllShops registers both `shop:open` and
--- `shop:crackSafe` at the same row's coords) -- see registerFromDb.
InteractionService.byDbId = {}

--- Register a new interaction
--- @param data table {x, y, z, range, label, action, options}
--- @return number interactionId
function InteractionService.register(data)
    local id = InteractionService.nextId
    InteractionService.nextId = InteractionService.nextId + 1
    
    InteractionService.registry[id] = {
        id = id,
        x = data.x,
        y = data.y,
        z = data.z,
        range = data.range or 2.0,
        label = data.label or 'Interact',
        action = data.action, -- Action ID to trigger
        options = data.options or {},
        enabled = true
    }
    
    print('[InteractionService] Registered interaction #' .. id .. ' at ' .. data.x .. ',' .. data.y .. ',' .. data.z)
    
    -- Broadcast to clients for streaming
    Obelisk.emitClient('core:server:interaction-add', -1, InteractionService.registry[id])
    
    return id
end

--- Like register(), but also records which persisted `interactions` row this
--- live registration came from, so it can later be found and mutated/removed
--- by that DB id via updateByDbId/setEnabledByDbId/unregisterById. One DB
--- row can back more than one live registration (see oblsk_shop's
--- registerAllShops) -- this appends to byDbId[dbId], it doesn't overwrite.
--- @param dbId number the `interactions` table row id this registration came from
--- @param data table same shape as register()
--- @return number interactionId (the live registry id, same as register())
function InteractionService.registerFromDb(dbId, data)
    local liveId = InteractionService.register(data)
    InteractionService.registry[liveId].dbInteractionId = dbId
    InteractionService.byDbId[dbId] = InteractionService.byDbId[dbId] or {}
    table.insert(InteractionService.byDbId[dbId], liveId)
    return liveId
end

--- Unregister an interaction
--- @param interactionId number
function InteractionService.unregister(interactionId)
    local interaction = InteractionService.registry[interactionId]
    if interaction then
        -- Clean up byDbId bookkeeping if this entry came from registerFromDb,
        -- so a direct unregister() (bypassing unregisterById) doesn't leave
        -- a stale array entry pointing at a now-dead registry id.
        local dbId = interaction.dbInteractionId
        if dbId and InteractionService.byDbId[dbId] then
            local liveIds = InteractionService.byDbId[dbId]
            for i = #liveIds, 1, -1 do
                if liveIds[i] == interactionId then
                    table.remove(liveIds, i)
                end
            end
            if #liveIds == 0 then
                InteractionService.byDbId[dbId] = nil
            end
        end

        InteractionService.registry[interactionId] = nil
        print('[InteractionService] Unregistered interaction #' .. interactionId)

        Obelisk.emitClient('core:server:interaction-remove', -1, interactionId)
    end
end

--- Unregisters every live registration tied to dbId (see registerFromDb).
--- Safe to call even if some/all of those live ids were already individually
--- unregistered (e.g. via unregister()) -- no double-free, no crash.
--- @param dbId number
function InteractionService.unregisterById(dbId)
    local liveIds = InteractionService.byDbId[dbId]
    if not liveIds then return end
    -- Copy first: unregister() mutates InteractionService.byDbId[dbId] (the
    -- same array/reference we'd otherwise be iterating), including clearing
    -- it entirely on the last removal.
    local toRemove = {}
    for _, liveId in ipairs(liveIds) do
        table.insert(toRemove, liveId)
    end
    for _, liveId in ipairs(toRemove) do
        InteractionService.unregister(liveId)
    end
    InteractionService.byDbId[dbId] = nil
end

--- Get interaction by ID
--- @param interactionId number
--- @return table|nil
function InteractionService.get(interactionId)
    return InteractionService.registry[interactionId]
end

--- Get all interactions
--- @return table
function InteractionService.getAll()
    return InteractionService.registry
end

--- Get interactions within range of coordinates
--- @param x number
--- @param y number
--- @param z number
--- @param range number Optional override range
--- @return table Array of interactions
function InteractionService.getNearby(x, y, z, range)
    local nearby = {}
    
    for id, interaction in pairs(InteractionService.registry) do
        if interaction.enabled then
            local dist = math.sqrt(
                (interaction.x - x)^2 + 
                (interaction.y - y)^2 + 
                (interaction.z - z)^2
            )
            
            local checkRange = range or interaction.range
            if dist <= checkRange then
                table.insert(nearby, interaction)
            end
        end
    end
    
    return nearby
end

--- Update interaction data
--- @param interactionId number
--- @param data table Fields to update
function InteractionService.update(interactionId, data)
    local interaction = InteractionService.registry[interactionId]
    if not interaction then return end
    
    for key, value in pairs(data) do
        interaction[key] = value
    end
    
    Obelisk.emitClient('core:server:interaction-update', -1, interaction)
end

--- Enable/disable interaction
--- @param interactionId number
--- @param enabled boolean
function InteractionService.setEnabled(interactionId, enabled)
    local interaction = InteractionService.registry[interactionId]
    if interaction then
        interaction.enabled = enabled
        Obelisk.emitClient('core:server:interaction-update', -1, interaction)
    end
end

--- Applies `data` (a shallow field patch, same shape as update()'s) to every
--- live registration tied to dbId. Callers whose dbId backs more than one
--- live registration with DIFFERENT per-registration fields (e.g. distinct
--- `label`/`action`/`options`, like oblsk_shop's two-registrations-per-row
--- case) must only pass fields that are actually shared/safe to apply to all
--- of them (typically just x/y/z/range) -- this function has no way to know
--- which fields are shared vs per-registration, it just patches everything
--- tied to dbId uniformly.
--- @param dbId number
--- @param data table
function InteractionService.updateByDbId(dbId, data)
    local liveIds = InteractionService.byDbId[dbId]
    if not liveIds then return end
    for _, liveId in ipairs(liveIds) do
        InteractionService.update(liveId, data)
    end
end

--- Same fan-out as updateByDbId, for enabled/disabled.
--- @param dbId number
--- @param enabled boolean
function InteractionService.setEnabledByDbId(dbId, enabled)
    local liveIds = InteractionService.byDbId[dbId]
    if not liveIds then return end
    for _, liveId in ipairs(liveIds) do
        InteractionService.setEnabled(liveId, enabled)
    end
end

local function interactionInRange(coords, interaction)
    if not coords or not interaction or not interaction.enabled then return false end
    local range = interaction.range or 2.0
    return WithinDistancePolicy.isWithinDistance(coords, interaction, range + 1.0)
end

local function matchesOption(interaction, key, value)
    if not key then return true end
    local actual = type(interaction.options) == 'table' and interaction.options[key]
    if type(actual) == 'number' and type(value) == 'string' then return actual == tonumber(value) end
    if type(actual) == 'string' and type(value) == 'number' then return tonumber(actual) == value end
    if type(actual) == 'string' and type(value) == 'string' then
        local actualNumber, valueNumber = tonumber(actual), tonumber(value)
        if actualNumber and valueNumber then return actualNumber == valueNumber end
    end
    return actual == value
end

local function findNearbyInteraction(coords, actionId, optionKey, optionValue, liveId)
    if liveId ~= nil then
        if type(liveId) ~= 'number' and type(liveId) ~= 'string' then return nil end
        liveId = tonumber(liveId)
        if not liveId or liveId < 1 or liveId % 1 ~= 0 then return nil end
        local interaction = InteractionService.registry[liveId]
        if interaction and interaction.id == liveId and interaction.action == actionId
            and matchesOption(interaction, optionKey, optionValue) and interactionInRange(coords, interaction) then
            return interaction
        end
        return nil
    end
    local best, bestDistance
    for id, interaction in pairs(InteractionService.registry) do
        if interaction.id == id and interaction.action == actionId and matchesOption(interaction, optionKey, optionValue)
            and interactionInRange(coords, interaction) then
            local dx, dy, dz = coords.x - interaction.x, coords.y - interaction.y, coords.z - interaction.z
            local distanceSquared = dx * dx + dy * dy + dz * dz
            if not bestDistance or distanceSquared < bestDistance or (distanceSquared == bestDistance and id < best.id) then
                best, bestDistance = interaction, distanceSquared
            end
        end
    end
    return best
end

--- Authorize a server-side operation against a live, nearby interaction.
--- A caller-provided live id only narrows the server registry lookup; no
--- client-supplied interaction record is accepted. Recheck mode preserves
--- access policies while avoiding a second cooldown charge.
--- @param player Player
--- @param actionId string Registered physical interaction action
--- @param optionKey string|nil Optional key in the server interaction options
--- @param optionValue number|string|nil Expected value for optionKey
--- @param liveId number|string|nil Optional live registry id
--- @return boolean allowed
--- @return table|string interaction or denial reason
function InteractionService.authorize(player, actionId, optionKey, optionValue, liveId)
    if type(actionId) ~= 'string' or actionId == '' then return false, 'Invalid interaction action' end
    if optionKey ~= nil and (type(optionKey) ~= 'string' or optionKey == '' or optionValue == nil
        or (type(optionValue) ~= 'number' and type(optionValue) ~= 'string')) then
        return false, 'Invalid interaction target'
    end
    if optionKey == nil and optionValue ~= nil then return false, 'Invalid interaction target' end

    local coords, initialPed = PlayerService.getPosition(player)
    if not coords then return false, 'Player is unavailable' end
    local initialAccessContext = getAccessContext(player)
    local interaction = findNearbyInteraction(coords, actionId, optionKey, optionValue, liveId)
    if not interaction then return false, 'No matching interaction is nearby' end

    if not PolicyService or type(PolicyService.checkSync) ~= 'function' then
        return false, 'Access checks are unavailable'
    end
    local allowed, policyReason = PolicyService.checkSync(player, 'action', actionId, true)
    if not allowed then return false, policyReason or 'Action access denied' end
    if interaction.dbInteractionId then
        allowed, policyReason = PolicyService.checkSync(player, 'interaction', interaction.dbInteractionId, true)
        if not allowed then return false, policyReason or 'Interaction access denied' end
    end

    local finalPed
    coords, finalPed = PlayerService.getPosition(player)
    if InteractionService.registry[interaction.id] ~= interaction
        or interaction.action ~= actionId
        or not matchesOption(interaction, optionKey, optionValue)
        or not coords or finalPed ~= initialPed
        or getAccessContext(player) ~= initialAccessContext
        or not interactionInRange(coords, interaction) then
        return false, 'Interaction access changed'
    end
    return true, interaction
end

--- Handle interaction use (triggered from client)
--- @param player Player
--- @param interactionId number
function InteractionService.use(player, interactionId)
    local interaction = InteractionService.registry[interactionId]

    if not interaction then
        print('[InteractionService] Error: Interaction not found: ' .. interactionId)
        return
    end

    if not interaction.enabled then
        print('[InteractionService] Error: Interaction disabled: ' .. interactionId)
        return
    end

    if not interactionInRange(PlayerService.getPosition(player), interaction) then
        print('[InteractionService] Player too far from interaction: ' .. interactionId)
        return
    end

    -- Check policies
    local function finishUse(allowed, reason)
        if not allowed then
            NotificationService.notify(player, {
                type = 'error',
                title = player:_('core.access_denied_title'),
                description = reason or player:_('core.interaction_denied')
            })
            return
        end

        if InteractionService.registry[interactionId] ~= interaction or not interactionInRange(PlayerService.getPosition(player), interaction) then
            print('[InteractionService] Interaction changed before use: ' .. tostring(interactionId))
            return
        end

        -- Execute the associated action and emit interaction:use only when
        -- its policy, before-hooks, and handler all report success.
        if interaction.action then
            local succeeded = ActionService.execute(player, interaction.action, {
                interactionId = interactionId,
                interaction = interaction
            })
            if not succeeded then return end
        end

        -- Interactions without an action still reach this extension point.
        Hooks.runHook('interaction:use', function() end, player, interaction)
    end

    if interaction.dbInteractionId and PolicyService then
        PolicyService.check(player, 'interaction', interaction.dbInteractionId, finishUse)
    else
        finishUse(true)
    end
end

--- Net event handlers
Obelisk.onClient('core:client:interaction-use', function(player, interactionId)
    InteractionService.use(player, interactionId)
end)

--- Send all interactions to a player (on join)
Obelisk.onClient('core:client:interaction-requestAll', function(player)
    Obelisk.emitClient('core:server:interaction-syncAll', player, InteractionService.registry)
end)

return InteractionService
