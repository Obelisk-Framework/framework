--- InteractionService - Spatial query system for world interactions
--- Manages interactions with coordinates and range-based queries
InteractionService = {}
InteractionService.registry = {}

--- Return a client-safe copy with current action availability.
local function clientInteraction(interaction)
    local payload = {}
    for key, value in pairs(interaction) do
        if key ~= 'persisted' then payload[key] = value end
    end
    payload.actionAvailable = interaction.action == nil
        or ActionService.isAvailable(interaction.action)
    return payload
end

--- Create an interaction. A supplied persisted row UUID is the runtime ID;
--- without one, create an ephemeral UUID that can be looked up the same way.
--- @param data table {id?, x, y, z, range?, label?, action?, options?, enabled?}
--- @return table|nil interaction
function InteractionService.create(data)
    local persisted = data.id ~= nil
    local id = data.id
    if not persisted then id = UUID.generate() end
    if not UUID.isValid(id) then
        return nil
    end

    local interaction = {
        id = id,
        x = data.x,
        y = data.y,
        z = data.z,
        range = data.range or 2.0,
        label = data.label or 'Interact',
        action = data.action or data.action_id,
        options = data.options or {},
        enabled = data.enabled ~= false,
        persisted = persisted,
    }

    InteractionService.registry[id] = interaction
    print('[InteractionService] Created interaction ' .. id .. ' at ' .. data.x .. ',' .. data.y .. ',' .. data.z)
    Obelisk.emitClient('core:server:interaction-add', -1, clientInteraction(interaction))
    return interaction
end

--- Find one interaction by its UUID.
--- @param id string
--- @return table|nil
function InteractionService.findById(id)
    if not UUID.isValid(id) then return nil end
    return InteractionService.registry[id]
end

--- Find interactions matching the supplied UUIDs, in the same order.
--- @param ... string interaction UUIDs
--- @return table[]
function InteractionService.findAllById(...)
    local found = {}
    for index = 1, select('#', ...) do
        local interaction = InteractionService.findById(select(index, ...))
        if interaction then table.insert(found, interaction) end
    end
    return found
end

--- Update an interaction without changing its identity or persistence origin.
--- @param id string
--- @param data table Fields to update
--- @return table|nil interaction
function InteractionService.update(id, data)
    local interaction = InteractionService.findById(id)
    if not interaction then return nil end

    for key, value in pairs(data) do
        if key ~= 'id' and key ~= 'persisted' then
            interaction[key] = value
        end
    end

    Obelisk.emitClient('core:server:interaction-update', -1, clientInteraction(interaction))
    return interaction
end

--- Remove one interaction by its UUID.
--- @param id string
--- @return boolean removed
function InteractionService.remove(id)
    local interaction = InteractionService.findById(id)
    if not interaction then return false end

    InteractionService.registry[id] = nil
    print('[InteractionService] Removed interaction ' .. id)
    Obelisk.emitClient('core:server:interaction-remove', -1, id)
    return true
end

--- Legacy name for creating a temporary interaction. Returns its UUID.
function InteractionService.register(data)
    local interaction = InteractionService.create(data)
    return interaction and interaction.id or nil
end

--- Legacy name for removing an interaction.
function InteractionService.unregister(id)
    return InteractionService.remove(id)
end

--- Legacy persisted-row alias. The supplied UUID is the runtime ID itself.
function InteractionService.registerFromDb(id, data)
    local persisted = {}
    for key, value in pairs(data) do persisted[key] = value end
    persisted.id = id
    local interaction = InteractionService.create(persisted)
    return interaction and interaction.id or nil
end

--- Legacy lookup alias.
function InteractionService.get(id)
    return InteractionService.findById(id)
end

--- Legacy all-interactions alias.
function InteractionService.getAll()
    return InteractionService.registry
end

--- Legacy enable/disable helper.
function InteractionService.setEnabled(id, enabled)
    return InteractionService.update(id, { enabled = enabled })
end

--- Legacy aliases for callers transitioning from database-specific names.
InteractionService.updateByDbId = InteractionService.update
InteractionService.setEnabledByDbId = InteractionService.setEnabled
InteractionService.unregisterById = InteractionService.remove

--- Get enabled interactions within range of coordinates.
--- @param x number
--- @param y number
--- @param z number
--- @param range number Optional override range
--- @return table[]
function InteractionService.getNearby(x, y, z, range)
    local nearby = {}
    for _, interaction in pairs(InteractionService.registry) do
        if interaction.enabled and (interaction.action == nil or ActionService.isAvailable(interaction.action)) then
            local dist = math.sqrt(
                (interaction.x - x)^2 +
                (interaction.y - y)^2 +
                (interaction.z - z)^2
            )
            if dist <= (range or interaction.range) then
                table.insert(nearby, interaction)
            end
        end
    end
    return nearby
end

--- Handle interaction use (triggered from client)
--- @param player Player
--- @param id string
function InteractionService.use(player, id)
    local interaction = InteractionService.findById(id)
    if not interaction then
        print('[InteractionService] Error: Interaction not found: ' .. tostring(id))
        return
    end
    if not interaction.enabled then
        print('[InteractionService] Error: Interaction disabled: ' .. id)
        return
    end
    if interaction.action and not ActionService.isAvailable(interaction.action) then
        print('[InteractionService] Error: Action unavailable for interaction: ' .. id)
        return
    end

    local playerPed = GetPlayerPed(player:getSource())
    local playerCoords = GetEntityCoords(playerPed)
    local dist = #(vector3(playerCoords.x, playerCoords.y, playerCoords.z) -
                   vector3(interaction.x, interaction.y, interaction.z))
    if dist > interaction.range + 1.0 then
        print('[InteractionService] Player too far from interaction: ' .. id)
        return
    end

    local function runInteraction()
        if interaction.action then
            local succeeded = ActionService.execute(player, interaction.action, {
                interactionId = interaction.id,
                interaction = interaction,
            })
            if not succeeded then return end
        end
        Hooks.runHook('interaction:use', function() end, player, interaction)
    end

    if interaction.persisted then
        local callOk, checkError = pcall(PolicyService.check, player, 'interaction', interaction.id, function(allowed, reason)
            if allowed then
                runInteraction()
                return
            end
            NotificationService.notify(player, {
                type = 'error',
                title = player:_('core.access_denied_title'),
                description = reason or player:_('core.interaction_denied'),
            })
        end)
        if not callOk then
            print('[InteractionService] Policy check failed for interaction ' .. id .. ': ' .. tostring(checkError))
            return false
        end
        return true
    end

    runInteraction()
    return true
end

Obelisk.onClient('core:client:interaction-use', function(player, interactionId)
    if type(interactionId) ~= 'string' then return end
    InteractionService.use(player, interactionId)
end)

Obelisk.onClient('core:client:interaction-requestAll', function(player)
    local interactions = {}
    for id, interaction in pairs(InteractionService.registry) do
        interactions[id] = clientInteraction(interaction)
    end
    Obelisk.emitClient('core:server:interaction-syncAll', player, interactions)
end)

Obelisk.on('core:server:action-availability-changed', function(actionId, _, actionUuid)
    for _, interaction in pairs(InteractionService.registry) do
        if interaction.action == actionId or (actionUuid and interaction.action == actionUuid) then
            Obelisk.emitClient('core:server:interaction-update', -1, clientInteraction(interaction))
        end
    end
end)

return InteractionService
