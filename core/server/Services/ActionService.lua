--- ActionService - Registry and execution system for game actions
--- Actions are named operations that can be triggered from various sources
--- (keybinds, interactions, UI, etc.)
ActionService = {}
local definitions = InternalDefinitionRegistry
local idToActionId = {}
local pendingRegistrations = {}

local function copy(value, seen)
    if type(value) ~= 'table' then return value end
    seen = seen or {}
    if seen[value] then return seen[value] end

    local result = {}
    seen[value] = result
    for key, item in pairs(value) do
        result[copy(key, seen)] = copy(item, seen)
    end
    local metatable = getmetatable(value)
    if type(metatable) == 'table' then setmetatable(result, metatable) end
    return result
end

local function metadata(entry)
    if not entry then return nil end
    return {
        id = entry.id,
        identifier = entry.identifier,
        dbId = entry.dbId,
        options = copy(entry.options),
    }
end

--- Register a new action
--- @param actionId string Unique identifier for the action
--- @param handler function Function to execute: function(player, data)
--- @param options table Optional metadata (description, etc.)
function ActionService.register(actionId, handler, options)
    if type(actionId) ~= 'string' or actionId == '' then
        error('ActionService.register: actionId must be a non-empty string', 2)
    end
    if type(handler) ~= 'function' then
        error('ActionService.register: handler must be a function', 2)
    end
    if options ~= nil and type(options) ~= 'table' then
        error('ActionService.register: options must be a table', 2)
    end

    local entry = {
        id = actionId,
        identifier = actionId,
        dbId = nil,
        handler = handler,
        options = copy(options or {}),
    }
    if not definitions.register('action', actionId, entry) then
        return false
    end

    table.insert(pendingRegistrations, actionId)
    if Database.isReady() then
        ActionService.flushPendingRegistrations()
    end
    return true
end

--- Persists every queued registration into the `actions` table. Safe to
--- call multiple times; already-persisted entries (entry.dbId already set)
--- are skipped. Called automatically by `register` once Database.isReady()
--- is true, and explicitly by bootstrap.lua right after migrations run, to
--- flush anything that was registered earlier (before the DB existed).
function ActionService.flushPendingRegistrations()
    local stillPending = {}
    for _, actionId in ipairs(pendingRegistrations) do
        local entry = definitions.get('action', actionId)
        if entry and not entry.dbId then
            local options = entry.options
            local existing = Action:where('name', actionId):first()
            local dbId
            if existing then
                existing:set('label', options.label)
                existing:set('description', options.description)
                existing:set('options', options)
                existing:save()
                dbId = existing.id
            else
                local action = Action:create({
                    name = actionId,
                    label = options.label,
                    description = options.description,
                    options = options,
                })
                dbId = action and action.id
            end
            if dbId then
                entry.dbId = dbId
                idToActionId[dbId] = actionId
                print('[ActionService] Registered action: ' .. actionId .. ' (db id ' .. tostring(dbId) .. ')')
            else
                print('[ActionService] ERROR: failed to persist action "' .. actionId .. '" to the actions table')
                table.insert(stillPending, actionId)
            end
        end
    end
    pendingRegistrations = stillPending
    if #stillPending > 0 then return false, 'persistence_failed' end
    return true
end

--- Reconcile action registrations with the available database before
--- allowing code-defined actions to execute through database-backed checks.
--- @return boolean success
--- @return string|nil reason
function ActionService.sync()
    if not Database.isReady() and not Database.connector then
        return false, 'database_not_ready'
    end

    local ok, synced, reason = pcall(ActionService.flushPendingRegistrations)
    if not ok then return false, tostring(synced) end
    if not synced then return false, reason end

    definitions.setSynchronized(true)
    return true
end

--- @param actionId string
--- @return number|nil
function ActionService.getDbId(actionId)
    local entry = definitions.get('action', actionId)
    return entry and entry.dbId or nil
end

--- @param dbId number
--- @return string|nil
function ActionService.resolveDbId(dbId)
    return idToActionId[dbId]
end

--- Execute an action and return its final outcome, awaiting asynchronous work.
--- @param player Player|nil
--- @param actionId string
--- @param data table|nil
--- @return boolean ok
--- @return string reason
function ActionService.execute(player, actionId, data)
    if not definitions.isSynchronized() then
        return false, 'not_synced'
    end

    local action = definitions.get('action', actionId)

    if not action then
        print('[ActionService] Error: Action not found: ' .. actionId)
        return false, 'error'
    end

    local result
    local pending = promise.new()

    local function finish(ok, reason)
        if result then return end
        result = {ok = ok, reason = reason}
        pending:resolve(result)
    end

    local function runAction()
        -- Hooks can inspect and mutate their copy without changing the
        -- parameters that the handler receives after the chain completes.
        local handlerData = copy(data)
        local beforeResults = Hooks.runHookAwaitable(
            'action:before:' .. actionId,
            player,
            copy(data)
        )
        for _, hookResult in ipairs(beforeResults) do
            if hookResult == false then
                print('[ActionService] Action cancelled by hook: ' .. actionId)
                finish(false, 'veto')
                return
            end
        end

        local success, result, reason = pcall(action.handler, player, handlerData)
        if not success then
            print('[ActionService] Error executing action ' .. actionId .. ': ' .. tostring(result))
            finish(false, 'error')
            return
        end

        if result == false then
            print('[ActionService] Action handler reported failure: ' .. actionId .. ': ' .. tostring(reason))
            finish(false, 'error')
            return
        end

        -- After-hook errors/timeouts do not undo a handler that already ran
        -- successfully. Hooks logs those failures independently.
        Hooks.runHookAwaitable('action:after:' .. actionId, player, copy(handlerData))
        finish(true, 'ok')
    end

    -- Preserve the policy callback contract; it can complete synchronously
    -- today and remain asynchronous for alternate policy backends.
    if PolicyService then
        local checkOk, checkError = pcall(PolicyService.check, player, 'action', actionId, function(allowed, reason)
            if not allowed then
                local source = player and player:getSource() or 'system'
                print('[ActionService] Action denied by policy: ' .. actionId .. ' for player ' .. tostring(source))
                if NotificationService and player then
                    NotificationService.notify(player, {
                        type = 'error',
                        title = player:_('core.access_denied_title'),
                        description = reason or player:_('core.action_denied')
                    })
                end
                finish(false, 'denied')
                return
            end
            runAction()
        end)
        if not checkOk then
            print('[ActionService] Policy check failed for ' .. actionId .. ': ' .. tostring(checkError))
            finish(false, 'error')
        end
    else
        runAction()
    end

    if not result then
        result = Citizen.Await(pending)
    end

    return result.ok, result.reason
end

--- Get action by ID
--- @param actionId string
--- @return table|nil
function ActionService.get(actionId)
    return metadata(definitions.get('action', actionId))
end

--- Get all registered actions
--- @return table
function ActionService.getAll()
    local result = {}
    for actionId, entry in pairs(definitions.all('action')) do
        result[actionId] = metadata(entry)
    end
    return result
end

--- Check if action exists
--- @param actionId string
--- @return boolean
function ActionService.exists(actionId)
    return definitions.get('action', actionId) ~= nil
end

--- Unregister an action
--- @param actionId string
function ActionService.unregister(actionId)
    local entry = definitions.get('action', actionId)
    if entry and entry.dbId then idToActionId[entry.dbId] = nil end
    definitions.unregister('action', actionId)
    print('[ActionService] Unregistered action: ' .. actionId)
end

--- Net event handler for client-triggered actions
Obelisk.onClient('core:client:action-execute', function(player, actionId, data)
    ActionService.execute(player, actionId, data)
end)

return ActionService
