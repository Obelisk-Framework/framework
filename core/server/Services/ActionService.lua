--- ActionService - Registry and execution system for game actions
--- Actions are named operations that can be triggered from various sources
--- (keybinds, interactions, UI, etc.)
ActionService = {}
ActionService.registry = {}
ActionService.idToActionId = {}
ActionService.pendingRegistrations = {}

--- Register a new action
--- @param actionId string Unique identifier for the action
--- @param handler function Function to execute: function(player, data)
--- @param options table Optional metadata (description, etc.)
function ActionService.register(actionId, handler, options)
    options = options or {}
    if ActionService.registry[actionId] then
        print('[ActionService] Warning: Overwriting existing action: ' .. actionId)
    end

    ActionService.registry[actionId] = { id = actionId, dbId = ActionService.registry[actionId] and ActionService.registry[actionId].dbId or nil, handler = handler, options = options }
    table.insert(ActionService.pendingRegistrations, actionId)

    if Database.isReady() then
        ActionService.flushPendingRegistrations()
    end
end

--- Persists every queued registration into the `actions` table. Safe to
--- call multiple times; already-persisted entries (entry.dbId already set)
--- are skipped. Called automatically by `register` once Database.isReady()
--- is true, and explicitly by bootstrap.lua right after migrations run, to
--- flush anything that was registered earlier (before the DB existed).
function ActionService.flushPendingRegistrations()
    local stillPending = {}
    for _, actionId in ipairs(ActionService.pendingRegistrations) do
        local entry = ActionService.registry[actionId]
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
                dbId = action.id
            end
            if dbId then
                entry.dbId = dbId
                ActionService.idToActionId[dbId] = actionId
                print('[ActionService] Registered action: ' .. actionId .. ' (db id ' .. dbId .. ')')
            else
                print('[ActionService] ERROR: failed to persist action "' .. actionId .. '" to the actions table')
                table.insert(stillPending, actionId)
            end
        end
    end
    ActionService.pendingRegistrations = stillPending
end

--- @param actionId string
--- @return number|nil
function ActionService.getDbId(actionId)
    local entry = ActionService.registry[actionId]
    return entry and entry.dbId
end

--- @param dbId number
--- @return string|nil
function ActionService.resolveDbId(dbId)
    return ActionService.idToActionId[dbId]
end

--- Execute an action and return its final outcome, awaiting asynchronous work.
--- @param player Player|nil
--- @param actionId string
--- @param data table|nil
--- @return boolean ok
--- @return string reason
function ActionService.execute(player, actionId, data)
    local action = ActionService.registry[actionId]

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
        Hooks.runHook('action:before:' .. actionId, function(results)
            for _, result in ipairs(results) do
                if result == false then
                    print('[ActionService] Action cancelled by hook: ' .. actionId)
                    finish(false, 'veto')
                    return
                end
            end

            local success, result, reason = pcall(action.handler, player, data)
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

            -- After-hook errors/timeouts do not undo a handler that already
            -- ran successfully. Hooks logs those failures independently.
            Hooks.runHook('action:after:' .. actionId, function()
                finish(true, 'ok')
            end, player, data)
        end, player, data)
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
    return ActionService.registry[actionId]
end

--- Get all registered actions
--- @return table
function ActionService.getAll()
    return ActionService.registry
end

--- Warn about startup actions that share a default key. Sharing remains
--- allowed because some servers intentionally expose multiple actions on
--- one key for their own dispatch setup.
function ActionService.warnDuplicateDefaultKeys()
    local actionIdsByKey = {}
    for actionId, action in pairs(ActionService.registry) do
        local key = action.options and action.options.default_key
        if type(key) == 'string' and key:match('%S') then
            actionIdsByKey[key] = actionIdsByKey[key] or {}
            table.insert(actionIdsByKey[key], actionId)
        end
    end

    for key, actionIds in pairs(actionIdsByKey) do
        if #actionIds > 1 then
            table.sort(actionIds)
            print('[ActionService] Warning: default key "' .. key .. '" is shared by actions: ' ..
                table.concat(actionIds, ', '))
        end
    end
end

--- Check if action exists
--- @param actionId string
--- @return boolean
function ActionService.exists(actionId)
    return ActionService.registry[actionId] ~= nil
end

--- Unregister an action
--- @param actionId string
function ActionService.unregister(actionId)
    ActionService.registry[actionId] = nil
    print('[ActionService] Unregistered action: ' .. actionId)
end

--- Net event handler for client-triggered actions
Obelisk.onClient('core:client:action-execute', function(player, actionId, data)
    ActionService.execute(player, actionId, data)
end)

return ActionService
