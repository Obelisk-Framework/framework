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

--- Restore persisted interactions whose action handlers are loaded by this
--- resource. Rows owned by plugins without an action_id keep their existing
--- plugin-specific boot path.
--- @return number number of interactions restored
function InteractionService.load()
    local restored = 0
    for _, interaction in ipairs(Interaction:all()) do
        local actionId = interaction.action_id
        local enabled = interaction.enabled == true or interaction.enabled == 1 or interaction.enabled == '1'
        if enabled and type(actionId) == 'string' and actionId ~= ''
            and ActionService.exists(actionId) and not InteractionService.byDbId[interaction.id] then
            InteractionService.registerFromDb(interaction.id, {
                x = interaction.x,
                y = interaction.y,
                z = interaction.z,
                range = interaction.range,
                label = interaction.label,
                action = actionId,
                options = interaction.options,
            })
            restored = restored + 1
        end
    end
    return restored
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
    local coords = { x = x, y = y, z = z }
    
    for id, interaction in pairs(InteractionService.registry) do
        if interaction.enabled then
            local dist = Math.distance(coords, interaction)
            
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
    return Math.isWithinDistance(coords, interaction, range + 1.0)
end

local function validInteractionId(id)
    return type(id) == 'number' and id >= 1 and id % 1 == 0
end

local function matchesOption(interaction, key, value)
    local actual = type(interaction.options) == 'table' and interaction.options[key]
    if type(actual) == 'number' and type(value) == 'string' then return actual == tonumber(value) end
    if type(actual) == 'string' and type(value) == 'number' then return tonumber(actual) == value end
    if type(actual) == 'string' and type(value) == 'string' then
        local actualNumber, valueNumber = tonumber(actual), tonumber(value)
        if actualNumber and valueNumber then return actualNumber == valueNumber end
    end
    return actual == value
end

local function normalizeSelector(selector)
    if type(selector) == 'number' then
        selector = { id = selector }
    end

    if type(selector) ~= 'table' then return nil, 'Invalid interaction selector' end
    for key in pairs(selector) do
        if key ~= 'id' and key ~= 'action' and key ~= 'options' then
            return nil, 'Invalid interaction selector'
        end
    end
    local hasId = selector.id ~= nil
    local hasAction = selector.action ~= nil
    if hasId == hasAction then return nil, 'Selector must specify either id or action' end

    if hasId then
        if not validInteractionId(selector.id) or selector.options ~= nil then
            return nil, 'Invalid interaction id selector'
        end
        return { id = selector.id }
    end

    if type(selector.action) ~= 'string' or selector.action == '' then
        return nil, 'Invalid interaction action selector'
    end
    local options = selector.options
    if options == nil then options = {} end
    if type(options) ~= 'table' then return nil, 'Invalid interaction options selector' end
    local snapshot = {}
    for key, value in pairs(options) do
        local valueType = type(value)
        if type(key) ~= 'string' or key == ''
            or (valueType ~= 'string' and valueType ~= 'number') then
            return nil, 'Invalid interaction options selector'
        end
        snapshot[key] = value
    end
    return { action = selector.action, options = snapshot }
end

local function matchesSelector(interaction, selector)
    if selector.id ~= nil then return interaction.id == selector.id end
    if interaction.action ~= selector.action then return false end
    for key, value in pairs(selector.options) do
        if not matchesOption(interaction, key, value) then return false end
    end
    return true
end

local function findNearbyInteraction(coords, selector)
    if selector.id ~= nil then
        local interaction = InteractionService.registry[selector.id]
        if interaction and interaction.id == selector.id and interactionInRange(coords, interaction) then
            return interaction
        end
        return nil
    end

    local best, bestDistance
    for id, interaction in pairs(InteractionService.registry) do
        if interaction and interaction.id == id and matchesSelector(interaction, selector)
            and interactionInRange(coords, interaction) then
            local distanceSquared = Math.distanceSquared(coords, interaction)
            if not bestDistance or distanceSquared < bestDistance or (distanceSquared == bestDistance and id < best.id) then
                best, bestDistance = interaction, distanceSquared
            end
        end
    end
    return best
end

local function resolveInteraction(player, selector)
    local normalized, selectorError = normalizeSelector(selector)
    if not normalized then return nil, selectorError end
    if type(player) ~= 'table' or type(player.getPosition) ~= 'function' then
        return nil, 'Player is unavailable'
    end
    local coords, ped = player:getPosition()
    if not coords then return nil, 'Player is unavailable' end
    local accessContext = getAccessContext(player)
    local interaction = findNearbyInteraction(coords, normalized)
    if not interaction then return nil, 'No matching interaction is nearby' end
    local actionId, dbInteractionId = interaction.action, interaction.dbInteractionId

    local function isFresh()
        if InteractionService.registry[interaction.id] ~= interaction
            or not matchesSelector(interaction, normalized)
            or interaction.action ~= actionId or interaction.dbInteractionId ~= dbInteractionId then
            return false
        end
        local currentCoords, currentPed = player:getPosition()
        return currentCoords ~= nil and currentPed == ped
            and getAccessContext(player) == accessContext
            and interactionInRange(currentCoords, interaction)
    end
    return interaction, isFresh
end

--- Authorize a server-side operation against a live, nearby interaction.
--- This revalidates access policies without charging action or interaction
--- cooldowns; no client-supplied interaction record is accepted.
--- @param player Player
--- @param selector table|number|string Action/id selector, or legacy actionId
--- @param optionKey string|nil Legacy option key
--- @param optionValue number|string|nil Legacy option value
--- @return boolean allowed
--- @return table|string interaction or denial reason
function InteractionService.authorize(player, selector, optionKey, optionValue)
    if type(selector) == 'string' then
        if optionKey ~= nil and (type(optionKey) ~= 'string' or optionKey == '' or optionValue == nil
            or (type(optionValue) ~= 'number' and type(optionValue) ~= 'string')) then
            return false, 'Invalid interaction target'
        end
        if optionKey == nil and optionValue ~= nil then return false, 'Invalid interaction target' end
        selector = { action = selector, options = optionKey and { [optionKey] = optionValue } }
    elseif optionKey ~= nil or optionValue ~= nil then
        return false, 'Invalid interaction selector'
    end

    local interaction, isFresh = resolveInteraction(player, selector)
    if not interaction then return false, isFresh end
    local actionId, dbInteractionId = interaction.action, interaction.dbInteractionId

    if not PolicyService or type(PolicyService.check) ~= 'function' then
        return false, 'Access checks are unavailable'
    end
    if actionId then
        local allowed, policyReason = PolicyService.check(player, 'action', actionId, nil, { accessOnly = true })
        if not allowed then return false, policyReason or 'Action access denied' end
    end
    if dbInteractionId then
        local allowed, policyReason = PolicyService.check(player, 'interaction', dbInteractionId, nil, { accessOnly = true })
        if not allowed then return false, policyReason or 'Interaction access denied' end
    end

    if not isFresh() then
        return false, 'Interaction access changed'
    end
    return true, interaction
end

--- Resolve and use an interaction. Network callers must send only a numeric id;
--- action/options selectors are for trusted server-side callers.
--- @param player Player
--- @param selector number|table Live id or {id=...}/{action=..., options=...}
function InteractionService.use(player, selector)
    local interaction, isFresh = resolveInteraction(player, selector)
    if not interaction then
        print('[InteractionService] Invalid or unavailable selector: ' .. tostring(isFresh))
        return
    end
    local actionId, dbInteractionId = interaction.action, interaction.dbInteractionId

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

        if not isFresh() then
            print('[InteractionService] Interaction changed before use: ' .. tostring(interaction.id))
            return
        end

        -- Execute the associated action and emit interaction:use only when
        -- its policy, before-hooks, and handler all report success.
        if actionId then
            local succeeded = ActionService.execute(player, actionId, {
                interactionId = interaction.id,
                interaction = interaction
            }, isFresh)
            if not succeeded or not isFresh() then return end
        end

        -- Interactions without an action still reach this extension point.
        Hooks.runHook('interaction:use', function() end, player, interaction)
    end

    if PolicyService then
        PolicyService.check(player, 'interaction', dbInteractionId or interaction.id, finishUse)
    else
        finishUse(true)
    end
end

--- Net event handlers
Obelisk.onClient('core:client:interaction-use', function(player, interactionId)
    if not validInteractionId(interactionId) then return end
    InteractionService.use(player, interactionId)
end)

--- Send all interactions to a player (on join)
Obelisk.onClient('core:client:interaction-requestAll', function(player)
    Obelisk.emitClient('core:server:interaction-syncAll', player, InteractionService.registry)
end)

return InteractionService
