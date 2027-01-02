--- PolicyService - Composable authorization middleware
--- Policies are functions that validate if a player can perform an action
--- Uses database tables for policy attachments: action_policy, interaction_policy
PolicyService = {}
local definitions = InternalDefinitionRegistry
local idToPolicyId = {}
local legacyNameToIdentifier = {}
local identifierToLegacyName = {}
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

--- Resource types with a backing "<type>_policy" pivot model. The resource
--- type selects which model/column pair to query, so it must never be
--- caller-controlled beyond this allowlist.
local RESOURCE_MODELS = {
    action = { model = ActionPolicy, idColumn = 'action_id' },
    interaction = { model = InteractionPolicy, idColumn = 'interaction_id' },
}

--- Resolve the pivot model and id column for a resource type, rejecting
--- anything outside the allowlist.
--- @param resourceType string
--- @return table model
--- @return string idColumn
local function resolveResourceModel(resourceType)
    local entry = RESOURCE_MODELS[resourceType]
    if not entry then
        error('PolicyService: invalid resource type "' .. tostring(resourceType) .. '"', 2)
    end
    return entry.model, entry.idColumn
end

local function resourceIdentifiers(resourceType, resourceId)
    if resourceType == 'action' and ActionService then
        resourceId = ActionService.resolveIdentifier(resourceId) or resourceId
        local legacyName = ActionService.resolveLegacyName(resourceId)
        if legacyName ~= resourceId then return {resourceId, legacyName} end
    end
    return {resourceId}
end

local function policyIdentifiers(policyId)
    local identifier = PolicyService.resolveIdentifier(policyId) or policyId
    local legacyName = PolicyService.resolveLegacyName(identifier)
    if legacyName ~= identifier then return identifier, {identifier, legacyName} end
    return identifier, {identifier}
end

--- Register a policy validator
--- @param policyId string Unique policy identifier
--- @param validator function function(player, resource, config) return boolean, reason
--- @param options table Optional metadata
function PolicyService.register(policyId, validator, options)
    if type(policyId) ~= 'string' or policyId == '' then
        error('PolicyService.register: policyId must be a non-empty string', 2)
    end
    if type(validator) ~= 'function' then
        error('PolicyService.register: validator must be a function', 2)
    end
    if options ~= nil and type(options) ~= 'table' then
        error('PolicyService.register: options must be a table', 2)
    end

    local entry = {
        id = policyId,
        identifier = policyId,
        validator = validator,
        options = copy(options or {}),
    }
    if not definitions.register('policy', policyId, entry) then return false end

    table.insert(pendingRegistrations, policyId)
    print('[PolicyService] Registered policy: ' .. policyId)
    if Database.isReady() then PolicyService.flushPendingRegistrations() end
    return true
end

--- Resolve a persisted legacy policy name to its stable identifier.
--- @param policyId string
--- @return string|nil
function PolicyService.resolveIdentifier(policyId)
    if type(policyId) ~= 'string' then return nil end
    if definitions.get('policy', policyId) then return policyId end
    return legacyNameToIdentifier[policyId]
end

--- Return the persisted legacy name for a stable identifier when one exists.
--- @param identifier string
--- @return string
function PolicyService.resolveLegacyName(identifier)
    return identifierToLegacyName[identifier] or identifier
end

local function rememberPolicy(policy)
    if not policy then return end
    local identifier = policy.identifier or policy.name
    if type(identifier) ~= 'string' or identifier == '' then return end

    if type(policy.name) == 'string' and policy.name ~= '' then
        legacyNameToIdentifier[policy.name] = identifier
        identifierToLegacyName[identifier] = policy.name
    end
    if policy.id then idToPolicyId[policy.id] = identifier end

    local entry = definitions.get('policy', identifier)
    if entry then entry.dbId = policy.id end
end

--- Persist new code definitions without replacing database configuration.
function PolicyService.flushPendingRegistrations()
    local stillPending = {}
    for _, policyId in ipairs(pendingRegistrations) do
        local entry = definitions.get('policy', policyId)
        if entry and not entry.dbId then
            local existing = Policy:where('identifier', policyId):first()
            if not existing then existing = Policy:where('name', policyId):first() end
            local dbId
            if existing then
                dbId = existing.id
                rememberPolicy(existing)
            else
                local options = entry.options
                local policy = Policy:create({
                    name = policyId,
                    identifier = policyId,
                    label = options.label,
                    description = options.description,
                })
                dbId = policy and policy.id
                rememberPolicy(policy)
            end
            if dbId then
                entry.dbId = dbId
            else
                table.insert(stillPending, policyId)
            end
        end
    end
    pendingRegistrations = stillPending
    if #stillPending > 0 then return false, 'persistence_failed' end
    return true
end

--- Reconcile policy definitions with persisted identities.
--- @return boolean success
--- @return string|nil reason
function PolicyService.sync()
    if not Database.isReady() and not Database.connector then
        return false, 'database_not_ready'
    end

    local ok, synced, reason = pcall(PolicyService.flushPendingRegistrations)
    if not ok then return false, tostring(synced) end
    if not synced then return false, reason end

    local indexed, indexError = pcall(function()
        for _, policy in ipairs(Policy:all()) do rememberPolicy(policy) end
    end)
    if not indexed then return false, tostring(indexError) end
    return true
end

--- @param policyId string
--- @return number|nil
function PolicyService.getDbId(policyId)
    local identifier = PolicyService.resolveIdentifier(policyId) or policyId
    local entry = definitions.get('policy', identifier)
    return entry and entry.dbId or nil
end

--- @param dbId number
--- @return string|nil
function PolicyService.resolveDbId(dbId)
    return idToPolicyId[dbId]
end

--- Return safe policy metadata without exposing its validator or mutable entry.
--- @param policyId string
--- @return table|nil
function PolicyService.get(policyId)
    local identifier = PolicyService.resolveIdentifier(policyId) or policyId
    return metadata(definitions.get('policy', identifier))
end

--- Return safe metadata for every registered policy.
--- @return table
function PolicyService.getAll()
    local result = {}
    for policyId, entry in pairs(definitions.all('policy')) do
        result[policyId] = metadata(entry)
    end
    return result
end

--- @param policyId string
--- @return boolean
function PolicyService.exists(policyId)
    local identifier = PolicyService.resolveIdentifier(policyId) or policyId
    return definitions.get('policy', identifier) ~= nil
end

--- Attach a policy to a resource (stores in database)
--- @param resourceType string 'interaction' or 'action'
--- @param resourceId any Resource identifier (interaction_id or action_id)
--- @param policyId string Policy to attach
--- @param config table Optional pivot data for policy configuration
function PolicyService.attach(resourceType, resourceId, policyId, config)
    local identifier, policyIds = policyIdentifiers(policyId)
    if not definitions.get('policy', identifier) then
        print('[PolicyService] Error: Policy not found: ' .. policyId)
        return false
    end
    local resourceIds = resourceIdentifiers(resourceType, resourceId)
    resourceId = resourceIds[1]
    
    local model, idColumn = resolveResourceModel(resourceType)

    -- Check if already attached
    local existing = model:whereIn(idColumn, resourceIds):whereIn('policy_id', policyIds):first()

    if existing then
        existing:set('data', config or {})
        existing:save()
        print('[PolicyService] Updated policy ' .. identifier .. ' for ' .. resourceType .. '#' .. tostring(resourceId))
    else
        model:create({
            [idColumn] = resourceId,
            policy_id = identifier,
            data = config or {},
        })
        print('[PolicyService] Attached policy ' .. identifier .. ' to ' .. resourceType .. '#' .. tostring(resourceId))
    end
    
    return true
end

--- Detach a policy from a resource (removes from database)
--- @param resourceType string 'interaction' or 'action'
--- @param resourceId any Resource identifier
--- @param policyId string Optional, detaches all if nil
function PolicyService.detach(resourceType, resourceId, policyId)
    local model, idColumn = resolveResourceModel(resourceType)
    local resourceIds = resourceIdentifiers(resourceType, resourceId)

    if policyId then
        local _, policyIds = policyIdentifiers(policyId)
        -- Remove specific policy
        model:whereIn(idColumn, resourceIds):whereIn('policy_id', policyIds):delete()
        print('[PolicyService] Detached policy ' .. policyId .. ' from ' .. resourceType .. '#' .. tostring(resourceId))
    else
        -- Remove all policies
        model:whereIn(idColumn, resourceIds):delete()
        print('[PolicyService] Detached all policies from ' .. resourceType .. '#' .. tostring(resourceId))
    end
end

--- Get all policies attached to a resource (from database)
--- @param resourceType string 'interaction' or 'action'
--- @param resourceId any Resource identifier
--- @return table Array of {policyId, config}
function PolicyService.getPolicies(resourceType, resourceId)
    local model, idColumn = resolveResourceModel(resourceType)

    local rows = model:whereIn(idColumn, resourceIdentifiers(resourceType, resourceId)):get()

    local policies = {}
    for _, row in ipairs(rows) do
        table.insert(policies, {
            policyId = PolicyService.resolveIdentifier(row.policy_id) or row.policy_id,
            config = row.data or {}
        })
    end

    return policies
end

--- Check if player passes all policies for a resource
--- @param player Player
--- @param resourceType string
--- @param resourceId any
--- @param callback function function(allowed, reason)
function PolicyService.check(player, resourceType, resourceId, callback)
    local policies = PolicyService.getPolicies(resourceType, resourceId)

    -- No policies = allow by default
    if #policies == 0 then
        callback(true)
        return
    end

    local index = 1

    local function checkNext()
        if index > #policies then
            -- All policies passed
            callback(true)
            return
        end

        local attachment = policies[index]
        index = index + 1

        local policy = definitions.get('policy', attachment.policyId)

        if not policy then
            print('[PolicyService] Warning: Policy not found: ' .. attachment.policyId)
            checkNext()
            return
        end

        -- Execute policy validator
        local success, allowed, reason = pcall(policy.validator, player, {
            type = resourceType,
            id = resourceId
        }, attachment.config)

        if not success then
            print('[PolicyService] Error in policy ' .. attachment.policyId .. ': ' .. tostring(allowed))
            callback(false, player and player:_('core.policy_check_failed') or 'Policy check failed')
            return
        end

        if not allowed then
            -- Policy failed - abort
            local source = player and player:getSource() or 'system'
            print('[PolicyService] Policy ' .. attachment.policyId .. ' denied access for player ' .. tostring(source))
            callback(false, reason or (player and player:_('core.policy_denied')) or 'Access denied by policy')
            return
        end

        -- Policy passed, check next
        checkNext()
    end

    checkNext()
end

--- Synchronous version of check (for use in sync contexts)
--- @param player Player
--- @param resourceType string
--- @param resourceId any
--- @return boolean allowed
--- @return string reason
function PolicyService.checkSync(player, resourceType, resourceId)
    local policies = PolicyService.getPolicies(resourceType, resourceId)

    if #policies == 0 then
        return true
    end

    for _, attachment in ipairs(policies) do
        local policy = definitions.get('policy', attachment.policyId)

        if policy then
            local success, allowed, reason = pcall(policy.validator, player, {
                type = resourceType,
                id = resourceId
            }, attachment.config)

            if not success then
                print('[PolicyService] Error in policy ' .. attachment.policyId .. ': ' .. tostring(allowed))
                return false, player and player:_('core.policy_check_failed') or 'Policy check failed'
            end

            if not allowed then
                return false, reason or (player and player:_('core.policy_denied')) or 'Access denied by policy'
            end
        end
    end

    return true
end

return PolicyService
