--- Group-scoped entity registry and targeted delivery.
EntityGroupService = {}
EntityGroupService.groups = {} -- {groupKey: {entityType: {entityId: record}}}
EntityGroupService.groupEntityOwners = {} -- {entityId: {groupKey, entityType}}

--- Clear persisted group entities while preserving the registry table.
function EntityGroupService.clear()
    for groupKey in pairs(EntityGroupService.groups) do
        EntityGroupService.groups[groupKey] = nil
    end
    EntityGroupService.groupEntityOwners = {}
end

--- Register an entity outside spatial chunks and optionally notify recipients.
--- @param groupKey string
--- @param entityType string
--- @param entityData table same shape `EntityStreamerService.register` accepts
--- @param targetSources number[]|nil numeric player sources to notify
--- @param buildEntityRecord function shared entity record builder
--- @return string UUID entity id
function EntityGroupService.registerGroupEntity(groupKey, entityType, entityData, targetSources, buildEntityRecord)
    local entityId
    if entityData.id ~= nil then
        if not UUID.isValid(entityData.id) then
            print('[EntityGroupService] Invalid persisted entity UUID: ' .. tostring(entityData.id))
            return nil
        end
        entityId = entityData.id
    else
        entityId = UUID.generate()
    end

    local existingOwner = EntityGroupService.groupEntityOwners[entityId]
    if existingOwner and (existingOwner.groupKey ~= groupKey or existingOwner.entityType ~= entityType) then
        print('[EntityGroupService] Entity UUID already belongs to another group: ' .. entityId)
        return nil
    end
    for _, byId in pairs(EntityStreamerService.entities) do
        if byId[entityId] then
            print('[EntityGroupService] Entity UUID already belongs to a spatial entity: ' .. entityId)
            return nil
        end
    end

    local record = buildEntityRecord(entityType, entityData, entityId)
    record.groupKey = groupKey
    EntityGroupService.groups[groupKey] = EntityGroupService.groups[groupKey] or {}
    EntityGroupService.groups[groupKey][entityType] = EntityGroupService.groups[groupKey][entityType] or {}
    EntityGroupService.groups[groupKey][entityType][entityId] = record
    EntityGroupService.groupEntityOwners[entityId] = { groupKey = groupKey, entityType = entityType }

    for _, target in ipairs(targetSources or {}) do
        Obelisk.emitClient('core:server:streamer-entityAdd', target, {
            entityId = entityId, entityType = entityType, data = record,
        })
    end

    return entityId
end

--- Remove a group entity by UUID and optionally notify recipients.
--- @param groupKey string
--- @param entityType string
--- @param entityId string UUID
--- @param targetSources number[]|nil numeric player sources to notify
--- @return boolean removed
function EntityGroupService.unregisterGroupEntity(groupKey, entityType, entityId, targetSources)
    local group = EntityGroupService.groups[groupKey]
    local records = group and group[entityType]
    if not records or not records[entityId] then return false end
    records[entityId] = nil

    local owner = EntityGroupService.groupEntityOwners[entityId]
    if owner and owner.groupKey == groupKey and owner.entityType == entityType then
        EntityGroupService.groupEntityOwners[entityId] = nil
    end

    for _, target in ipairs(targetSources or {}) do
        Obelisk.emitClient('core:server:streamer-entityRemove', target, {
            entityId = entityId, entityType = entityType,
        })
    end
    return true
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
