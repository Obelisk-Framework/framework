--- EntityStreamerService - Chunk-based spatial entity streaming
--- Efficiently manages entities (peds, markers, objects, pickups) based on player position
EntityStreamerService = {}
EntityStreamerService.chunkSize = 100.0 -- Size of each chunk in game units
EntityStreamerService.entities = {} -- {entityType: {entityId: entityData}}
EntityStreamerService.chunks = {} -- {chunkKey: {entityType: {entityId}}}
EntityStreamerService.playerChunks = {} -- {playerId: {currentChunk, activeChunks[]}}
EntityStreamerService.entityTypes = {'ped', 'marker', 'object', 'pickup', 'blip'}
EntityStreamerService.perPlayerCaps = { ped = 256, object = 2048, pickup = 70 }
EntityStreamerService.globalBudgets  = { ped = 2048, object = 16384, pickup = 700 }
EntityStreamerService.globalSpawnedCounts = { ped = 0, object = 0, pickup = 0 }
EntityStreamerService.chunkPlayerRefs = {} -- {chunkKey: number of players with this chunk active}
EntityStreamerService.networkedOwners = {} -- {entityId: source}, who owns a networked entity
EntityStreamerService.playerLoad = {} -- {[source]={ped=N, object=N, pickup=N}}

--- Group-entity registry: a shell (or any future non-spatial grouping) gets
--- its entities keyed by an opaque string instead of a spatial chunk, since
--- coordinate-based partitioning provides no value when every group's
--- entities sit at the same shared coordinate (see the shell builder
--- follow-up design). Entirely separate from `.entities`/`.chunks` -- no
--- budget, no tier, no hysteresis; a group's caller is responsible for
--- knowing who should see it (see `registerGroupEntity`'s `targetSources`).
EntityStreamerService.groups = {} -- {groupKey: {entityType: {entityId: record}}}
EntityStreamerService.restorers = {} -- {ownerType: callback(row, decodedData) -> descriptor}
EntityStreamerService.initialized = false

--- Register a package-owned restore callback for explicitly group-scoped
--- persisted entities. Ownership metadata alone does not change streaming:
--- only `row.data.streamingGroup` selects this path, so ordinary owned
--- doors, vehicles, and other entities continue through spatial chunks.
--- Register callbacks while server scripts load, before bootstrap calls init.
--- Callback result: { entityType = string, entityData = table }.
--- @param ownerType string persisted Entity.owner_type
--- @param callback function(row, decodedData) -> descriptor|nil, reason
function EntityStreamerService.registerRestorer(ownerType, callback)
    if EntityStreamerService.initialized then
        error('EntityStreamerService.registerRestorer must run before init')
    end
    if type(ownerType) ~= 'string' or ownerType == '' then
        error('EntityStreamerService.registerRestorer requires a non-empty owner type')
    end
    if type(callback) ~= 'function' then
        error('EntityStreamerService.registerRestorer requires a callback')
    end
    if EntityStreamerService.restorers[ownerType] then
        error('EntityStreamerService restorer already registered for owner type ' .. ownerType)
    end

    EntityStreamerService.restorers[ownerType] = callback
    return true
end

local function skipGroupRestore(row, reason)
    print('[EntityStreamerService] Skipping grouped entity row #' .. tostring(row.id) .. ': ' .. reason)
end

--- Initialize the streamer: reset in-memory state, then load every
--- currently-enabled entity from the database and register it.
function EntityStreamerService.init()
    EntityStreamerService.initialized = true
    for _, entityType in ipairs(EntityStreamerService.entityTypes) do
        EntityStreamerService.entities[entityType] = {}
    end
    EntityStreamerService.chunks = {}
    EntityStreamerService.groups = {}
    EntityStreamerService.playerLoad = {}
    EntityStreamerService.globalSpawnedCounts = { ped = 0, object = 0, pickup = 0 }

    local rows = Entity:where('enabled', true):get()
    for _, row in ipairs(rows) do
        -- `Entity:where(...):get()` is a model-mediated query (opened off
        -- the `Entity` model, so `.model` is attached), and `get()` has been
        -- model-aware since the ORM sync-rename work: it already runs
        -- BaseModel:decodeJsonCasts on every row. So `row.data` normally
        -- arrives here pre-decoded as a table already. The type-check/decode
        -- below is just a defensive fallback in case that ever isn't true
        -- (e.g. a future direct/raw read path), not the primary decode step.
        local decodedData = row.data
        if type(decodedData) == 'string' then
            local ok, parsed = pcall(json.decode, decodedData)
            decodedData = (ok and type(parsed) == 'table') and parsed or {}
        elseif type(decodedData) ~= 'table' then
            decodedData = {}
        end

        if decodedData.streamingGroup ~= nil then
            -- A persisted group marker is authoritative. Malformed metadata,
            -- a missing plugin, or a failed restorer must never fall through
            -- into spatial registration at a shared anchor coordinate.
            local groupKey = decodedData.streamingGroup
            if type(groupKey) ~= 'string' or groupKey == '' then
                skipGroupRestore(row, 'invalid streamingGroup marker')
            elseif type(row.owner_type) ~= 'string' or row.owner_type == '' or row.owner_id == nil then
                skipGroupRestore(row, 'owner_type and owner_id are required')
            else
                local restorer = EntityStreamerService.restorers[row.owner_type]
                if not restorer then
                    skipGroupRestore(row, 'no restorer registered for owner type ' .. row.owner_type)
                else
                    local ok, descriptor, reason = pcall(restorer, row, decodedData)
                    if not ok then
                        skipGroupRestore(row, 'restorer failed: ' .. tostring(descriptor))
                    elseif type(descriptor) ~= 'table' then
                        skipGroupRestore(row, tostring(reason or 'restorer returned no descriptor'))
                    elseif type(descriptor.entityType) ~= 'string' or
                           not EntityStreamerService.entities[descriptor.entityType] then
                        skipGroupRestore(row, 'restorer returned an invalid entity type')
                    elseif type(descriptor.entityData) ~= 'table' or descriptor.entityData.id == nil then
                        skipGroupRestore(row, 'restorer must return entityData with a stable id')
                    else
                        EntityStreamerService.registerGroupEntity(
                            groupKey, descriptor.entityType, descriptor.entityData
                        )
                    end
                end
            end
        else
            -- `id = row.id` keys the runtime entity id off the real DB primary key
            -- rather than a timestamp+random pair, which collided in practice when
            -- a whole table's worth of rows registered inside one second.
            EntityStreamerService.register(row.entity_type, {
                id = row.id,
                x = row.x, y = row.y, z = row.z, heading = row.heading,
                model = row.model, networked = row.networked, data = row.data,
            })
        end
    end

    print('[EntityStreamerService] Initialized, processed ' .. #rows .. ' persisted rows')
end

--- Get chunk key from coordinates
--- @param x number
--- @param y number
--- @return string chunkKey
function EntityStreamerService.getChunkKey(x, y)
    local chunkX = math.floor(x / EntityStreamerService.chunkSize)
    local chunkY = math.floor(y / EntityStreamerService.chunkSize)
    return chunkX .. '_' .. chunkY
end

--- Get surrounding chunk keys
--- @param chunkKey string
--- @param radius number Number of chunks in each direction (default 1)
--- @return table Array of chunk keys
function EntityStreamerService.getSurroundingChunks(chunkKey, radius)
    radius = radius or 1
    local chunks = {}
    
    local baseX, baseY = chunkKey:match('(-?%d+)_(-?%d+)')
    baseX = tonumber(baseX)
    baseY = tonumber(baseY)
    
    for x = -radius, radius do
        for y = -radius, radius do
            table.insert(chunks, (baseX + x) .. '_' .. (baseY + y))
        end
    end
    
    return chunks
end

--- Axis-aligned bounds of a chunk.
--- @param chunkKey string
--- @return number minX, number minY, number maxX, number maxY
function EntityStreamerService.getChunkBounds(chunkKey)
    local chunkX, chunkY = chunkKey:match('(-?%d+)_(-?%d+)')
    chunkX, chunkY = tonumber(chunkX), tonumber(chunkY)
    local size = EntityStreamerService.chunkSize
    return chunkX * size, chunkY * size, (chunkX + 1) * size, (chunkY + 1) * size
end

--- How far (x, y) is outside chunkKey's bounds. 0 if still inside.
--- @param x number
--- @param y number
--- @param chunkKey string
--- @return number
function EntityStreamerService.distancePastBoundary(x, y, chunkKey)
    local minX, minY, maxX, maxY = EntityStreamerService.getChunkBounds(chunkKey)
    local dx = math.max(minX - x, 0, x - maxX)
    local dy = math.max(minY - y, 0, y - maxY)
    return math.max(dx, dy)
end

--- The chunk one step away from chunkKey in the direction `heading` points.
--- FiveM heading convention: 0 = north (+Y), 90 = west (-X), 180 = south
--- (-Y), 270 = east (+X).
--- @param chunkKey string
--- @param heading number degrees, 0-360
--- @return string
function EntityStreamerService.getOffsetChunk(chunkKey, heading)
    local chunkX, chunkY = chunkKey:match('(-?%d+)_(-?%d+)')
    chunkX, chunkY = tonumber(chunkX), tonumber(chunkY)

    local rad = math.rad(heading)
    local dx = -math.sin(rad)
    local dy = math.cos(rad)

    local offsetX = dx > 0.5 and 1 or (dx < -0.5 and -1 or 0)
    local offsetY = dy > 0.5 and 1 or (dy < -0.5 and -1 or 0)

    return (chunkX + offsetX) .. '_' .. (chunkY + offsetY)
end

--- The facing chunk (one step from currentChunk toward heading) and the
--- look-ahead chunk (one further step past that, same direction).
--- @param currentChunk string
--- @param heading number
--- @return string facingChunk, string lookaheadChunk
function EntityStreamerService.getPrecacheChunk(currentChunk, heading)
    local facingChunk = EntityStreamerService.getOffsetChunk(currentChunk, heading)
    local lookaheadChunk = EntityStreamerService.getOffsetChunk(facingChunk, heading)
    return facingChunk, lookaheadChunk
end

--- Count budget-relevant entities (ped/object/pickup) in a chunk, per type.
--- Markers and blips never consume an entity handle, so they're free.
--- @param chunkKey string
--- @return table {ped=N, object=N, pickup=N}
function EntityStreamerService.countEntitiesInChunkByType(chunkKey)
    local chunk = EntityStreamerService.chunks[chunkKey]
    local counts = {}
    for entityType in pairs(EntityStreamerService.perPlayerCaps) do
        local n = 0
        if chunk and chunk[entityType] then
            for _ in pairs(chunk[entityType]) do n = n + 1 end
        end
        counts[entityType] = n
    end
    return counts
end

--- Per-type projected addition for chunks not yet referenced by any player.
--- @param chunkList string[]
--- @return table {ped=N, object=N, pickup=N}
local function projectedAdditionByType(chunkList)
    local addition = {}
    for entityType in pairs(EntityStreamerService.perPlayerCaps) do
        addition[entityType] = 0
    end
    for _, chunkKey in ipairs(chunkList) do
        if (EntityStreamerService.chunkPlayerRefs[chunkKey] or 0) == 0 then
            local counts = EntityStreamerService.countEntitiesInChunkByType(chunkKey)
            for entityType, n in pairs(counts) do
                addition[entityType] = addition[entityType] + n
            end
        end
    end
    return addition
end

--- Pick the highest tier (widest chunk set) that fits within the global
--- per-type entity budgets. Tier 3 (current chunk only) always succeeds.
--- @param currentChunk string
--- @param facingChunk string
--- @param source number player source (used by per-player gate, Task 2)
--- @return string[] chunkList, number tier
function EntityStreamerService.selectTier(currentChunk, facingChunk, source)
    local function fitsGlobal(addition)
        for entityType, n in pairs(addition) do
            local cap = EntityStreamerService.globalBudgets[entityType] or math.huge
            if (EntityStreamerService.globalSpawnedCounts[entityType] or 0) + n > cap then
                return false
            end
        end
        return true
    end

    local function fitsPlayer(addition)
        if not source then return true end
        local load = EntityStreamerService.playerLoad[source] or {}
        for entityType, n in pairs(addition) do
            local cap = EntityStreamerService.perPlayerCaps[entityType] or math.huge
            if (load[entityType] or 0) + n > cap then
                return false
            end
        end
        return true
    end

    -- Per-player projection: counts entities in chunks NOT already in this
    -- player's own active set. A chunk held by another player is still a
    -- full cost for this player if they don't already have it active.
    local playerProjection = function(chunkList)
        local playerData = EntityStreamerService.playerChunks[source]
        local playerActive = playerData and playerData.activeChunks or {}
        local addition = {}
        for entityType in pairs(EntityStreamerService.perPlayerCaps) do
            addition[entityType] = 0
        end
        for _, chunkKey in ipairs(chunkList) do
            local alreadyActive = false
            for _, activeChunk in ipairs(playerActive) do
                if activeChunk == chunkKey then alreadyActive = true; break end
            end
            if not alreadyActive then
                local counts = EntityStreamerService.countEntitiesInChunkByType(chunkKey)
                for entityType, n in pairs(counts) do
                    addition[entityType] = addition[entityType] + n
                end
            end
        end
        return addition
    end

    local tier1 = EntityStreamerService.getSurroundingChunks(currentChunk, 1)
    local globalAdd1 = projectedAdditionByType(tier1)
    local playerAdd1 = playerProjection(tier1)
    if fitsGlobal(globalAdd1) and fitsPlayer(playerAdd1) then
        return tier1, 1
    end

    local tier2 = { currentChunk, facingChunk }
    local globalAdd2 = projectedAdditionByType(tier2)
    local playerAdd2 = playerProjection(tier2)
    if fitsGlobal(globalAdd2) and fitsPlayer(playerAdd2) then
        return tier2, 2
    end

    return { currentChunk }, 3
end

--- Build the flat record `register`/`registerGroupEntity` both produce: `id`/
--- `type`/`x`/`y`/`z`/`networked` as named fields, every other key of
--- `entityData` (and its nested `data` json blob) shallow-copied onto the
--- same table. Shared so the chunk and group registries stay byte-identical
--- in shape.
--- @param entityType string
--- @param entityData table
--- @param entityId string
--- @return table
function EntityStreamerService.buildEntityRecord(entityType, entityData, entityId)
    local record = {}
    for key, value in pairs(entityData) do
        -- `data` (the json column) is spread rather than nested, so its
        -- type-specific fields are readable at the same level as `model`.
        if key ~= 'data' and key ~= 'id' then record[key] = value end
    end
    if type(entityData.data) == 'table' then
        for key, value in pairs(entityData.data) do
            if key ~= 'id' then record[key] = value end
        end
    end
    record.id = entityId
    record.type = entityType
    record.x = entityData.x
    record.y = entityData.y
    record.z = entityData.z
    record.networked = entityData.networked or false
    return record
end

--- Register an entity.
---
--- The stored record is FLAT: `id`/`type`/`x`/`y`/`z`/`networked` are named
--- fields, and every other key of `entityData` (plus every key of its nested
--- `data` json blob, which is where type-specific fields like `scenario`,
--- `sprite` or `markerType` live per the schema) is shallow-copied onto the
--- SAME table. The record is what gets sent to the client as the `data` field
--- of an entityAdd/precache payload, so the client's `data.model` accessor
--- resolves directly -- no extra nesting layer in between.
---
--- @param entityType string Type of entity (ped, marker, object, pickup, blip)
--- @param entityData table Entity data including x, y, z coordinates. An
---        optional `id` (the DB row's primary key) makes the runtime entity id
---        stable and collision-free; without one a timestamp+random id is minted.
--- @return string entityId
function EntityStreamerService.register(entityType, entityData)
    if not EntityStreamerService.entities[entityType] then
        print('[EntityStreamerService] Error: Invalid entity type: ' .. entityType)
        return nil
    end

    -- Prefer a caller-supplied (database) id: unique per type by construction.
    -- The time+random fallback only covers entities registered without one.
    local entityId
    if entityData.id ~= nil then
        entityId = entityType .. '_' .. tostring(entityData.id)
    else
        entityId = entityType .. '_' .. os.time() .. '_' .. math.random(1000, 9999)
    end

    local record = EntityStreamerService.buildEntityRecord(entityType, entityData, entityId)

    EntityStreamerService.entities[entityType][entityId] = record

    -- Add to chunk
    local chunkKey = EntityStreamerService.getChunkKey(entityData.x, entityData.y)
    
    if not EntityStreamerService.chunks[chunkKey] then
        EntityStreamerService.chunks[chunkKey] = {}
    end
    
    if not EntityStreamerService.chunks[chunkKey][entityType] then
        EntityStreamerService.chunks[chunkKey][entityType] = {}
    end
    
    EntityStreamerService.chunks[chunkKey][entityType][entityId] = true
    
    print('[EntityStreamerService] Registered ' .. entityType .. ' #' .. entityId .. ' at chunk ' .. chunkKey)
    
    -- Broadcast to nearby players. Note: this is unreachable today -- register()'s
    -- only caller is init(), which runs at boot before any player has connected,
    -- so playerChunks is always empty here. A future runtime caller would also
    -- need the budget/ref accounting that updatePlayerChunks owns.
    EntityStreamerService.broadcastToChunk(chunkKey, 'core:server:streamer-entityAdd', {
        entityId = entityId,
        entityType = entityType,
        data = EntityStreamerService.entities[entityType][entityId]
    })
    
    return entityId
end

--- Unregister an entity
--- @param entityType string
--- @param entityId string
function EntityStreamerService.unregister(entityType, entityId)
    local entity = EntityStreamerService.entities[entityType][entityId]
    
    if not entity then return end
    
    -- Remove from chunk
    local chunkKey = EntityStreamerService.getChunkKey(entity.x, entity.y)
    
    if EntityStreamerService.chunks[chunkKey] and 
       EntityStreamerService.chunks[chunkKey][entityType] then
        EntityStreamerService.chunks[chunkKey][entityType][entityId] = nil
    end
    
    -- Remove from entities
    EntityStreamerService.entities[entityType][entityId] = nil
    
    -- Broadcast removal
    EntityStreamerService.broadcastToChunk(chunkKey, 'core:server:streamer-entityRemove', {
        entityId = entityId,
        entityType = entityType
    })
    
    print('[EntityStreamerService] Unregistered ' .. entityType .. ' #' .. entityId)
end

--- @param groupKey string
--- @param entityType string
--- @param entityData table same shape `register` accepts
--- @param targetSources number[]|nil player sources to immediately notify
---   via entityAdd; nil/empty registers without broadcasting (e.g. loading
---   at boot before anyone's connected)
--- @return string entityId
function EntityStreamerService.registerGroupEntity(groupKey, entityType, entityData, targetSources)
    -- Namespaced with `groupKey` so this id can never collide with a chunk
    -- entity's id in the client's flat `EntityStreamerService.entities`
    -- keyspace: `register()` mints `entityType_id` off an `entities.id`,
    -- this mints off a `shell_objects.id` (or similar per-group primary
    -- key) from a completely different table, so the two spaces overlap
    -- once both registries are populated at runtime.
    local entityId
    if entityData.id ~= nil then
        entityId = groupKey .. ':' .. entityType .. '_' .. tostring(entityData.id)
    else
        entityId = groupKey .. ':' .. entityType .. '_' .. os.time() .. '_' .. math.random(1000, 9999)
    end

    local record = EntityStreamerService.buildEntityRecord(entityType, entityData, entityId)

    EntityStreamerService.groups[groupKey] = EntityStreamerService.groups[groupKey] or {}
    EntityStreamerService.groups[groupKey][entityType] = EntityStreamerService.groups[groupKey][entityType] or {}
    EntityStreamerService.groups[groupKey][entityType][entityId] = record

    for _, target in ipairs(targetSources or {}) do
        Obelisk.emitClient('core:server:streamer-entityAdd', target, {
            entityId = entityId, entityType = entityType, data = record,
        })
    end

    return entityId
end

--- @param groupKey string
--- @param entityType string
--- @param entityId string the BARE id (`entityType .. '_' .. id`, matching
---   what a caller like ShellObjectService.remove already constructs) --
---   NOT the full namespaced id `registerGroupEntity` returns. This function
---   namespaces it the same way `registerGroupEntity` does, so the two stay
---   symmetric and existing callers that already mint `entityType_id`
---   strings need no change.
--- @param targetSources number[]|nil player sources to notify via entityRemove
function EntityStreamerService.unregisterGroupEntity(groupKey, entityType, entityId, targetSources)
    local namespacedId = groupKey .. ':' .. entityId

    local group = EntityStreamerService.groups[groupKey]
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
function EntityStreamerService.getGroupEntityRecords(groupKey)
    local records = {}
    for entityType, entityIds in pairs(EntityStreamerService.groups[groupKey] or {}) do
        for entityId, record in pairs(entityIds) do
            table.insert(records, { entityId = entityId, entityType = entityType, data = record })
        end
    end
    return records
end

--- Sends every entity currently in `groupKey` to `player` as entityAdd
--- events -- the "catch this player up" call for whenever they enter a
--- shell that already has furniture in it.
--- @param player Player
--- @param groupKey string
function EntityStreamerService.sendGroupEntitiesTo(player, groupKey)
    for _, record in ipairs(EntityStreamerService.getGroupEntityRecords(groupKey)) do
        player:emit('core:server:streamer-entityAdd', record)
    end
end

--- Despawns every entity currently in `groupKey` for `player` -- the
--- counterpart to sendGroupEntitiesTo, called when a player leaves a
--- group (e.g. exits a shell) so their client doesn't keep rendering
--- furniture they can no longer legitimately see.
--- @param player Player
--- @param groupKey string
function EntityStreamerService.despawnGroupEntitiesFor(player, groupKey)
    for _, record in ipairs(EntityStreamerService.getGroupEntityRecords(groupKey)) do
        player:emit('core:server:streamer-entityRemove', {
            entityId = record.entityId, entityType = record.entityType,
        })
    end
end

--- Drop one player's reference to a chunk, and once nobody references it,
--- give its entities' budget cost back to the global pool. Shared by the
--- ordinary unload path (updatePlayerChunks) and the disconnect path
--- (handlePlayerDropped) so the two can't drift apart.
--- @param chunkKey string
function EntityStreamerService.releaseChunkRef(chunkKey)
    EntityStreamerService.chunkPlayerRefs[chunkKey] = math.max(
        (EntityStreamerService.chunkPlayerRefs[chunkKey] or 1) - 1, 0)
    if EntityStreamerService.chunkPlayerRefs[chunkKey] == 0 then
        local freed = EntityStreamerService.countEntitiesInChunkByType(chunkKey)
        for entityType, n in pairs(freed) do
            EntityStreamerService.globalSpawnedCounts[entityType] =
                math.max((EntityStreamerService.globalSpawnedCounts[entityType] or 0) - n, 0)
        end
    end
end

local function selectTierWithHysteresis(playerData, currentChunk, facingChunk, source)
    local candidateChunks, candidateTier = EntityStreamerService.selectTier(
        currentChunk, facingChunk, source)

    -- Tier hysteresis: only commit a tier change after 2 consecutive ticks agree.
    if playerData.pendingTier == candidateTier then
        playerData.pendingTierTicks = playerData.pendingTierTicks + 1
    else
        playerData.pendingTier = candidateTier
        playerData.pendingTierTicks = 1
    end

    local committedTier = playerData.committedTier
    if committedTier == nil or playerData.pendingTierTicks >= 2 then
        committedTier = candidateTier
        playerData.committedTier = candidateTier
    end
    return committedTier == candidateTier and candidateChunks
        or select(1, EntityStreamerService.selectTierChunksForTier(currentChunk, facingChunk, committedTier))
end

local function getChunkDeltas(oldActiveChunks, newActiveChunks, x, y)
    -- Chunks to load: in the new set, not already active.
    local chunksToLoad = {}
    for _, chunk in ipairs(newActiveChunks) do
        local alreadyActive = false
        for _, oldChunk in ipairs(oldActiveChunks) do
            if oldChunk == chunk then alreadyActive = true break end
        end
        if not alreadyActive then table.insert(chunksToLoad, chunk) end
    end

    -- Chunks to unload: in the old set, not in the new set, AND the player
    -- is more than 15 units past that chunk's boundary (boundary hysteresis).
    local chunksToUnload = {}
    for _, oldChunk in ipairs(oldActiveChunks) do
        local stillActive = false
        for _, chunk in ipairs(newActiveChunks) do
            if chunk == oldChunk then stillActive = true break end
        end
        if not stillActive and EntityStreamerService.distancePastBoundary(x, y, oldChunk) > 15 then
            table.insert(chunksToUnload, oldChunk)
        end
    end
    return chunksToLoad, chunksToUnload
end

--- Update player's active chunks, applying tier selection, boundary
--- hysteresis, and tier hysteresis.
--- @param player Player
--- @param x number
--- @param y number
--- @param facingChunk string the chunk key the player is currently facing
function EntityStreamerService.updatePlayerChunks(player, x, y, facingChunk)
    local currentChunk = EntityStreamerService.getChunkKey(x, y)

    -- facingChunk is nil until Task 4 wires the real caller (which computes
    -- it from heading); fall back to the current chunk so tier 2's candidate
    -- set is still a safe, well-formed chunk pair rather than a nil key.
    facingChunk = facingChunk or currentChunk

    local src = player:getSource()
    if not EntityStreamerService.playerLoad[src] then
        EntityStreamerService.playerLoad[src] = { ped = 0, object = 0, pickup = 0 }
    end

    if not EntityStreamerService.playerChunks[player:getSource()] then
        EntityStreamerService.playerChunks[player:getSource()] = {
            currentChunk = currentChunk,
            activeChunks = {},
            pendingTier = nil,
            pendingTierTicks = 0,
        }
    end
    local playerData = EntityStreamerService.playerChunks[player:getSource()]

    local oldActiveChunks = playerData.activeChunks
    local newActiveChunks = selectTierWithHysteresis(
        playerData, currentChunk, facingChunk, player:getSource())
    local chunksToLoad, chunksToUnload = getChunkDeltas(oldActiveChunks, newActiveChunks, x, y)

    for _, chunk in ipairs(chunksToLoad) do
        EntityStreamerService.chunkPlayerRefs[chunk] = (EntityStreamerService.chunkPlayerRefs[chunk] or 0) + 1
        if EntityStreamerService.chunkPlayerRefs[chunk] == 1 then
            local added = EntityStreamerService.countEntitiesInChunkByType(chunk)
            for entityType, n in pairs(added) do
                EntityStreamerService.globalSpawnedCounts[entityType] =
                    (EntityStreamerService.globalSpawnedCounts[entityType] or 0) + n
            end
        end
        -- Maintain per-player load
        local added = EntityStreamerService.countEntitiesInChunkByType(chunk)
        for entityType, n in pairs(added) do
            EntityStreamerService.playerLoad[src][entityType] =
                (EntityStreamerService.playerLoad[src][entityType] or 0) + n
        end
        EntityStreamerService.loadChunkForPlayer(player, chunk)
    end

    for _, chunk in ipairs(chunksToUnload) do
        EntityStreamerService.releaseChunkRef(chunk)
        local freed = EntityStreamerService.countEntitiesInChunkByType(chunk)
        for entityType, n in pairs(freed) do
            EntityStreamerService.playerLoad[src][entityType] =
                math.max((EntityStreamerService.playerLoad[src][entityType] or 0) - n, 0)
        end
        EntityStreamerService.unloadChunkForPlayer(player, chunk)
    end

    -- Rebuild the active set: kept-old (not unloaded) + newly loaded.
    local rebuiltActive = {}
    for _, oldChunk in ipairs(oldActiveChunks) do
        local wasUnloaded = false
        for _, unloaded in ipairs(chunksToUnload) do
            if unloaded == oldChunk then wasUnloaded = true break end
        end
        if not wasUnloaded then table.insert(rebuiltActive, oldChunk) end
    end
    for _, chunk in ipairs(chunksToLoad) do table.insert(rebuiltActive, chunk) end

    playerData.currentChunk = currentChunk
    playerData.activeChunks = rebuiltActive
end

--- Re-derive the chunk list for an already-committed tier, without
--- re-running budget projection (used only when the committed tier
--- differs from this tick's freshly-selected candidate tier).
--- @param currentChunk string
--- @param facingChunk string
--- @param tier number
--- @return string[]
function EntityStreamerService.selectTierChunksForTier(currentChunk, facingChunk, tier)
    if tier == 1 then return EntityStreamerService.getSurroundingChunks(currentChunk, 1) end
    if tier == 2 then return { currentChunk, facingChunk } end
    return { currentChunk }
end

--- Load a chunk for a player. Local-only entities are sent to every
--- player who loads the chunk; networked entities are sent only to
--- whichever player becomes their owner (first loader), relying on
--- OneSync to replicate the resulting networked game entity to everyone
--- else nearby.
--- @param player Player
--- @param chunkKey string
function EntityStreamerService.loadChunkForPlayer(player, chunkKey)
    local chunk = EntityStreamerService.chunks[chunkKey]

    if not chunk then return end

    for entityType, entities in pairs(chunk) do
        for entityId, _ in pairs(entities) do
            local entityData = EntityStreamerService.entities[entityType][entityId]

            if entityData then
                local shouldSend = true
                if entityData.networked then
                    if EntityStreamerService.networkedOwners[entityId] then
                        shouldSend = false
                    else
                        EntityStreamerService.networkedOwners[entityId] = player:getSource()
                    end
                end

                if shouldSend then
                    player:emit('core:server:streamer-entityAdd', {
                        entityId = entityId,
                        entityType = entityType,
                        data = entityData
                    })
                end
            end
        end
    end
end

--- Unload a chunk for a player. The client deletes each entity it was told
--- to spawn -- including networked ones it owned, which OneSync destroys for
--- everyone -- so ownership must be released here too, otherwise the
--- spawn-once gate in loadChunkForPlayer would keep pointing at a player who
--- no longer has the entity and nobody could ever respawn it.
--- @param player Player
--- @param chunkKey string
function EntityStreamerService.unloadChunkForPlayer(player, chunkKey)
    local chunk = EntityStreamerService.chunks[chunkKey]

    if not chunk then return end

    -- Tell client to remove entities from this chunk
    for entityType, entities in pairs(chunk) do
        for entityId, _ in pairs(entities) do
            if EntityStreamerService.networkedOwners[entityId] == player:getSource() then
                EntityStreamerService.networkedOwners[entityId] = nil
            end

            player:emit('core:server:streamer-entityRemove', {
                entityId = entityId,
                entityType = entityType
            })
        end
    end
end

--- Broadcast event to all players in a chunk
--- @param chunkKey string
--- @param eventName string
--- @param data table
function EntityStreamerService.broadcastToChunk(chunkKey, eventName, data)
    for playerId, playerData in pairs(EntityStreamerService.playerChunks) do
        for _, activeChunk in ipairs(playerData.activeChunks) do
            if activeChunk == chunkKey then
                local player = PlayerService.get(playerId)
                if player then
                    player:emit(eventName, data)
                end
                break
            end
        end
    end
end

--- Get all entities in a chunk
--- @param chunkKey string
--- @return table
function EntityStreamerService.getChunkEntities(chunkKey)
    return EntityStreamerService.chunks[chunkKey] or {}
end

--- Resolve a chunk's raw entity-id index into a flat array of full entity
--- records, the same {entityId, entityType, data} shape entityAdd already
--- sends -- so precache payloads and real spawn payloads share one shape.
--- @param chunkKey string
--- @return table[]
function EntityStreamerService.getChunkEntityRecords(chunkKey)
    local records = {}
    for entityType, entityIds in pairs(EntityStreamerService.getChunkEntities(chunkKey)) do
        for entityId, _ in pairs(entityIds) do
            local entityData = EntityStreamerService.entities[entityType][entityId]
            if entityData then
                table.insert(records, { entityId = entityId, entityType = entityType, data = entityData })
            end
        end
    end
    return records
end

--- Clean up player data on disconnect: release their chunk references (and
--- the budget those chunks were holding), drop their chunk tracking, and
--- release ownership of any networked entities they were responsible for.
function EntityStreamerService.handlePlayerDropped()
    local source = source

    local playerData = EntityStreamerService.playerChunks[source]
    if playerData then
        for _, chunkKey in ipairs(playerData.activeChunks or {}) do
            EntityStreamerService.releaseChunkRef(chunkKey)
        end
    end

    EntityStreamerService.playerChunks[source] = nil
    EntityStreamerService.playerLoad[source] = nil

    for entityId, ownerSource in pairs(EntityStreamerService.networkedOwners) do
        if ownerSource == source then
            EntityStreamerService.networkedOwners[entityId] = nil
        end
    end
end

Obelisk.on('playerDropped', EntityStreamerService.handlePlayerDropped)

--- Reverse-map: bag name (e.g. "entity:1234") → entityId. Built from
--- client-set streamerId state bags so we can clear networkedOwners when
--- an entity is destroyed without relying on playerDropped alone.
local networkedBagEntities = {}

Obelisk.onStateBag('streamerId', 'entity:', function(bagName, _, value)
    if value then
        networkedBagEntities[bagName] = value
    else
        local entityId = networkedBagEntities[bagName]
        if entityId then
            EntityStreamerService.networkedOwners[entityId] = nil
            networkedBagEntities[bagName] = nil
        end
    end
end)

--- Net events
Obelisk.onClient('core:client:streamer-updatePosition', function(player, x, y, heading)
    local currentChunk = EntityStreamerService.getChunkKey(x, y)
    local facingChunk, lookaheadChunk = EntityStreamerService.getPrecacheChunk(currentChunk, heading or 0.0)

    EntityStreamerService.updatePlayerChunks(player, x, y, facingChunk)

    player:emit('core:server:streamer-precache', {
        chunkKey = lookaheadChunk,
        entities = EntityStreamerService.getChunkEntityRecords(lookaheadChunk),
    })
end)

-- NOTE: a 'core:client:streamer-requestChunk' handler used to live here. It
-- called loadChunkForPlayer with a client-supplied chunk key, bypassing the
-- tier/budget/ref-count accounting in updatePlayerChunks entirely and letting
-- a client claim networked-entity ownership for free. Nothing in the codebase
-- ever emitted it, so it was removed rather than retrofitted. Any future
-- client-driven chunk request must go through updatePlayerChunks.

return EntityStreamerService
