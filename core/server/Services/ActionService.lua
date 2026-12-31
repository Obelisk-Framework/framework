--- ActionService - Registry and execution system for game actions
--- Actions are named operations that can be triggered from various sources
--- (keybinds, interactions, UI, etc.)
ActionService = {}
ActionService.registry = {}
ActionService.idToActionId = {}
ActionService.pendingRegistrations = {}
ActionService.pendingRegistrationSet = {}

local function notifyAvailabilityChanged(actionId, id)
    local action = ActionService.registry[actionId]
    Obelisk.emit('core:server:action-availability-changed', actionId,
        action ~= nil and type(action.handler) == 'function', id or (action and action.id))
end

--- Register or replace a named action. Its UUID stays stable across replaces.
--- @param actionId string Unique business name for the action
--- @param handler function Function to execute: function(player, data)
--- @param options table Optional metadata (description, etc.)
function ActionService.register(actionId, handler, options)
    if type(actionId) ~= 'string' or UUID.isValid(actionId) then
        error('ActionService: action names must be non-UUID strings')
    end
    options = options or {}
    local previous = ActionService.registry[actionId]
    if previous then
        print('[ActionService] Warning: Overwriting existing action: ' .. actionId)
    end

    local id = previous and previous.id or nil
    local entry = { id = id, name = actionId, handler = handler, options = options }
    ActionService.registry[actionId] = entry
    if id then ActionService.idToActionId[id] = actionId end
    if not ActionService.pendingRegistrationSet[actionId] then
        ActionService.pendingRegistrationSet[actionId] = true
        table.insert(ActionService.pendingRegistrations, actionId)
    end

    if Database.isReady() then
        ActionService.flushPendingRegistrations()
    end
end

--- Persist every registered action into `actions`, preserving its UUID when
--- updating the row already stored under its name. Safe to retry after failure.
function ActionService.flushPendingRegistrations()
    local stillPending = {}
    local stillPendingSet = {}
    for _, actionId in ipairs(ActionService.pendingRegistrations) do
        local entry = ActionService.registry[actionId]
        if entry then
            local options = entry.options
            local existing = Action:where('name', actionId):first()
            local persistedId
            if existing then
                persistedId = existing.id
                existing:set('label', options.label)
                existing:set('description', options.description)
                existing:set('options', options)
                existing:save()
            else
                local id = entry.id or UUID.generate()
                if not UUID.isValid(id) then error('ActionService: UUID.generate returned an invalid UUID') end
                local action = Action:create({
                    id = id,
                    name = actionId,
                    label = options.label,
                    description = options.description,
                    options = options,
                })
                persistedId = action and action.id
            end

            if UUID.isValid(persistedId) then
                if entry.id ~= persistedId then
                    if entry.id then ActionService.idToActionId[entry.id] = nil end
                    entry.id = persistedId
                end
                ActionService.idToActionId[entry.id] = actionId
                print('[ActionService] Registered action: ' .. actionId .. ' (id ' .. entry.id .. ')')
                notifyAvailabilityChanged(actionId, entry.id)
            else
                print('[ActionService] ERROR: failed to persist action "' .. actionId .. '" to the actions table')
                table.insert(stillPending, actionId)
                stillPendingSet[actionId] = true
            end
        end
    end
    ActionService.pendingRegistrations = stillPending
    ActionService.pendingRegistrationSet = stillPendingSet
end

--- Get a registered action's UUID by its business name.
--- @param actionId string
--- @return string|nil
function ActionService.getId(actionId)
    local action = ActionService.registry[actionId]
    return action and action.id
end

--- Legacy alias for getId.
ActionService.getDbId = ActionService.getId

--- Resolve a registered action name or UUID to its runtime entry.
--- @param reference string
--- @return table|nil runtime action entry
function ActionService.resolve(reference)
    if type(reference) ~= 'string' then return nil end
    local action = ActionService.registry[reference]
    if action then return action end
    if not UUID.isValid(reference) then return nil end
    local actionId = ActionService.idToActionId[reference]
    return actionId and ActionService.registry[actionId] or nil
end

--- Legacy alias for resolving an action UUID.
function ActionService.resolveDbId(id)
    if not UUID.isValid(id) then return nil end
    local action = ActionService.resolve(id)
    return action and action.name or nil
end

--- Whether a reference resolves to an action with an executable handler.
--- @param reference string
--- @return boolean
function ActionService.isAvailable(reference)
    local action = ActionService.resolve(reference)
    return action ~= nil and type(action.handler) == 'function'
end

--- Persisted action rows remain visible even when their runtime handler is absent.
--- @return table[] rows with `available` reflecting the runtime registry
function ActionService.getCatalog()
    local catalog = {}
    for _, action in ipairs(Action:all()) do
        local row = action:toTable()
        row.available = ActionService.isAvailable(row.name)
        table.insert(catalog, row)
    end
    return catalog
end

--- Execute an action and report its final outcome through callback.
--- The callback may run asynchronously when hook implementations do.
--- @param player Player
--- @param actionReference string
--- @param data table|nil
--- @param callback function|nil function(ok, reason), where reason is ok|denied|veto|error
function ActionService.executeWithOutcome(player, actionReference, data, callback)
    callback = callback or function() end
    local completed = false
    local function finish(ok, reason)
        if completed then return end
        completed = true
        callback(ok, reason)
    end

    local action = ActionService.resolve(actionReference)
    if not action then
        print('[ActionService] Error: Action not found: ' .. tostring(actionReference))
        finish(false, 'error')
        return false
    end
    if type(action.handler) ~= 'function' then
        print('[ActionService] Action unavailable: ' .. action.name)
        finish(false, 'error')
        return false
    end
    local actionName = action.name

    local function runAction()
        Hooks.runHook('action:before:' .. actionName, function(results)
            for _, result in ipairs(results) do
                if result == false then
                    print('[ActionService] Action cancelled by hook: ' .. actionName)
                    finish(false, 'veto')
                    return
                end
            end

            local success, result, reason = pcall(action.handler, player, data)
            if not success then
                print('[ActionService] Error executing action ' .. actionName .. ': ' .. tostring(result))
                finish(false, 'error')
                return
            end
            if result == false then
                print('[ActionService] Action handler reported failure: ' .. actionName .. ': ' .. tostring(reason))
                finish(false, 'error')
                return
            end

            Hooks.runHook('action:after:' .. actionName, function()
                finish(true, 'ok')
            end, player, data)
        end, player, data)
    end

    local policyCallOk, policyError = pcall(PolicyService.check, player, 'action', actionName, function(allowed, reason)
        if completed then return end
        if not allowed then
            local source = player and player:getSource() or 'system'
            print('[ActionService] Action denied by policy: ' .. actionName .. ' for player ' .. tostring(source))
            if player then
                NotificationService.notify(player, {
                    type = 'error',
                    title = player:_('core.access_denied_title'),
                    description = reason or player:_('core.action_denied'),
                })
            end
            finish(false, 'denied')
            return
        end
        runAction()
    end)
    if not policyCallOk then
        print('[ActionService] Policy check failed for ' .. actionName .. ': ' .. tostring(policyError))
        finish(false, 'error')
    end

    return true
end

--- Execute a named action or UUID and return its final outcome.
--- @param player Player
--- @param actionReference string
--- @param data table|nil
--- @return boolean ok, string reason
function ActionService.execute(player, actionReference, data)
    local result
    local pending = promise.new()
    ActionService.executeWithOutcome(player, actionReference, data, function(ok, reason)
        result = { ok = ok, reason = reason }
        pending:resolve(result)
    end)
    if not result then result = Citizen.Await(pending) end
    return result.ok, result.reason
end

--- Get one action by business name or UUID.
function ActionService.get(reference)
    return ActionService.resolve(reference)
end

--- Get all registered actions, keyed by business name.
function ActionService.getAll()
    return ActionService.registry
end

--- Check if an action name or UUID resolves.
function ActionService.exists(reference)
    return ActionService.resolve(reference) ~= nil
end

--- Unregister an action by name or UUID.
function ActionService.unregister(reference)
    local action = ActionService.resolve(reference)
    if not action then return false end
    ActionService.registry[action.name] = nil
    if action.id then ActionService.idToActionId[action.id] = nil end
    print('[ActionService] Unregistered action: ' .. action.name)
    notifyAvailabilityChanged(action.name, action.id)
    return true
end

Obelisk.onClient('core:client:action-execute', function(player, actionId, data)
    if type(actionId) ~= 'string' then return end
    ActionService.execute(player, actionId, data)
end)

return ActionService
