--- Group-scoped entity registry and targeted delivery.
EntityGroupService = {}
EntityGroupService.groups = {} -- {groupKey: {entityType: {entityId: record}}}

--- Clear persisted group entities while preserving the registry table.
function EntityGroupService.clear()
    for groupKey in pairs(EntityGroupService.groups) do
        EntityGroupService.groups[groupKey] = nil
    end
end

--- Register an entity outside spatial chunks and optionally notify recipients.
--- @param groupKey string
--- @param entityType string
--- @param entityData table same shape `EntityStreamerService.register` accepts
--- @param targetSources number[]|nil numeric player sources to notify
--- @param buildEntityRecord function shared entity record builder
--- @return string namespaced entity id
function EntityGroupService.registerGroupEntity(groupKey, entityType, entityData, targetSources, buildEntityRecord)
    local entityId
    if entityData.id ~= nil then
        entityId = groupKey .. ':' .. entityType .. '_' .. tostring(entityData.id)
    else
        entityId = groupKey .. ':' .. entityType .. '_' .. os.time() .. '_' .. math.random(1000, 9999)
    end

    local record = buildEntityRecord(entityType, entityData, entityId)
    EntityGroupService.groups[groupKey] = EntityGroupService.groups[groupKey] or {}
    EntityGroupService.groups[groupKey][entityType] = EntityGroupService.groups[groupKey][entityType] or {}
    EntityGroupService.groups[groupKey][entityType][entityId] = record

    for _, target in ipairs(targetSources or {}) do
        Obelisk.emitClient('core:server:streamer-entityAdd', target, {
            entityId = entityId, entityType = entityType, data = record,
        })
    end

    return entityId
end

--- Remove a group entity by its bare `entityType_id` and optionally notify recipients.
--- @param groupKey string
--- @param entityType string
--- @param entityId string bare id, not the stored group-prefixed id
--- @param targetSources number[]|nil numeric player sources to notify
function EntityGroupService.unregisterGroupEntity(groupKey, entityType, entityId, targetSources)
    local namespacedId = groupKey .. ':' .. entityId

    local group = EntityGroupService.groups[groupKey]
    if group and group[entityType] then
        group[entityType][namespacedId] = nil
    end

    for _, target in ipairs(targetSources or {}) do
        Obelisk.emitClient('core:server:streamer-entityRemove', target, {
            entityId = namespacedId, entityType = entityType,
        })
    end
end

--- @param groupKey string
--- @return table[] { entityId, entityType, data }
function EntityGroupService.getGroupEntityRecords(groupKey)
    local records = {}
    for entityType, entityIds in pairs(EntityGroupService.groups[groupKey] or {}) do
        for entityId, record in pairs(entityIds) do
            table.insert(records, { entityId = entityId, entityType = entityType, data = record })
        end
    end
    return records
end

--- Send every entity in a group to one player.
--- @param player Player
--- @param groupKey string
function EntityGroupService.sendGroupEntitiesTo(player, groupKey)
    for _, record in ipairs(EntityGroupService.getGroupEntityRecords(groupKey)) do
        player:emit('core:server:streamer-entityAdd', record)
    end
end

--- Remove every entity in a group from one player.
--- @param player Player
--- @param groupKey string
function EntityGroupService.despawnGroupEntitiesFor(player, groupKey)
    for _, record in ipairs(EntityGroupService.getGroupEntityRecords(groupKey)) do
        player:emit('core:server:streamer-entityRemove', {
            entityId = record.entityId, entityType = record.entityType,
        })
    end
end

return EntityGroupService
