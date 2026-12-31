--- Client InteractionService - Manages nearby interactions and displays prompts
InteractionService = {}
InteractionService.interactions = {}
InteractionService.nearbyInteractions = {}
InteractionService.closestInteraction = nil
InteractionService.SPATIAL_INDEX_THRESHOLD = 256
InteractionService.SPATIAL_INDEX_CELL_SIZE = 64
InteractionService.spatialIndexActive = false

local interactionCount, spatialCells, spatialCellById, spatialIndexMaxRange = 0, {}, {}, 0
local function isFiniteNumber(value) return type(value) == 'number' and value == value and value ~= math.huge and value ~= -math.huge end
local function getCellKey(x, y, z) local size = InteractionService.SPATIAL_INDEX_CELL_SIZE; return ('%d:%d:%d'):format(math.floor(x / size), math.floor(y / size), math.floor(z / size)) end
local function clearSpatialIndex()
    InteractionService.spatialIndexActive = false
    spatialCells, spatialCellById, spatialIndexMaxRange = {}, {}, 0
end
local function removeFromSpatialIndex(interactionId)
    local key = spatialCellById[interactionId]
    if not key then return end
    local cell = spatialCells[key]
    cell.ids[interactionId] = nil
    cell.count = cell.count - 1
    if cell.count == 0 then
        spatialCells[key] = nil
    end
    spatialCellById[interactionId] = nil
end
local function addToSpatialIndex(interactionId, interaction)
    if not isFiniteNumber(interaction.x) or not isFiniteNumber(interaction.y) or not isFiniteNumber(interaction.z) then
        return
    end
    local key = getCellKey(interaction.x, interaction.y, interaction.z)
    local cell = spatialCells[key]
    if not cell then
        cell = {ids = {}, count = 0}
        spatialCells[key] = cell
    end
    cell.ids[interactionId] = true
    cell.count = cell.count + 1
    spatialCellById[interactionId] = key
    if type(interaction.range) == 'number' and interaction.range > spatialIndexMaxRange then
        spatialIndexMaxRange = interaction.range
    end
end
local function recomputeSpatialIndexMaxRange()
    local maxRange = 0
    for interactionId in pairs(spatialCellById) do
        local interaction = InteractionService.interactions[interactionId]
        if interaction and type(interaction.range) == 'number' and interaction.range > maxRange then maxRange = interaction.range end
    end
    spatialIndexMaxRange = maxRange
end
local function rebuildSpatialIndex()
    clearSpatialIndex()
    interactionCount = table.count(InteractionService.interactions)
    if interactionCount < InteractionService.SPATIAL_INDEX_THRESHOLD then return end
    InteractionService.spatialIndexActive = true
    for interactionId, interaction in pairs(InteractionService.interactions) do
        addToSpatialIndex(interactionId, interaction)
    end
end
local function addInteraction(interaction)
    local interactionId = interaction.id
    local existing = InteractionService.interactions[interactionId]
    local oldRange = existing and existing.range
    local oldMaximumRange = spatialIndexMaxRange
    if existing then removeFromSpatialIndex(interactionId) end
    InteractionService.interactions[interactionId] = interaction
    if not existing then interactionCount = interactionCount + 1 end
    if InteractionService.spatialIndexActive then
        addToSpatialIndex(interactionId, interaction)
        if existing and oldRange == oldMaximumRange and interaction.range ~= oldRange
            and (not isFiniteNumber(interaction.range) or interaction.range < oldRange) then
            recomputeSpatialIndexMaxRange()
        end
    elseif interactionCount >= InteractionService.SPATIAL_INDEX_THRESHOLD then
        rebuildSpatialIndex()
    end
end
local function removeInteraction(interactionId)
    local interaction = InteractionService.interactions[interactionId]
    if not interaction then return end
    local wasAtMaximumRange = interaction.range == spatialIndexMaxRange
    if InteractionService.spatialIndexActive then removeFromSpatialIndex(interactionId) end
    InteractionService.interactions[interactionId] = nil
    interactionCount = interactionCount - 1
    if interactionCount < InteractionService.SPATIAL_INDEX_THRESHOLD then
        clearSpatialIndex()
    elseif InteractionService.spatialIndexActive and wasAtMaximumRange then
        recomputeSpatialIndexMaxRange()
    end
end
--- Sync all interactions from server
Obelisk.onServer('core:server:interaction-syncAll', function(interactions)
    InteractionService.interactions = interactions or {}
    rebuildSpatialIndex()
    print('[InteractionService] Synced ' .. table.count(InteractionService.interactions) .. ' interactions')
end)

--- Add a new interaction
Obelisk.onServer('core:server:interaction-add', function(interaction)
    addInteraction(interaction)
    print('[InteractionService] Added interaction #' .. interaction.id)
end)

--- Remove an interaction
Obelisk.onServer('core:server:interaction-remove', function(interactionId)
    removeInteraction(interactionId)
    print('[InteractionService] Removed interaction #' .. interactionId)
end)

--- Update an interaction
Obelisk.onServer('core:server:interaction-update', function(interaction)
    addInteraction(interaction)
end)

--- Update nearby interactions based on player position
function InteractionService.updateNearby()
    local playerPed = PlayerPedId()
    local playerCoords = GetEntityCoords(playerPed)
    
    InteractionService.nearbyInteractions = {}
    InteractionService.closestInteraction = nil
    local closestDist = math.huge
    
    local function checkInteraction(interaction)
        if interaction.enabled and (interaction.action == nil or interaction.actionAvailable == true) then
            local interactionCoords = vector3(interaction.x, interaction.y, interaction.z)
            local dist = #(playerCoords - interactionCoords)
            
            if dist <= interaction.range then
                table.insert(InteractionService.nearbyInteractions, {
                    interaction = interaction,
                    distance = dist
                })
                
                if dist < closestDist then
                    closestDist = dist
                    InteractionService.closestInteraction = interaction
                end
            end
        end
    end

    local searchRange = spatialIndexMaxRange
    if not InteractionService.spatialIndexActive
        or not isFiniteNumber(playerCoords.x) or not isFiniteNumber(playerCoords.y) or not isFiniteNumber(playerCoords.z)
        or not isFiniteNumber(searchRange) or searchRange < 0
        or searchRange > InteractionService.SPATIAL_INDEX_CELL_SIZE * 2 then
        for _, interaction in pairs(InteractionService.interactions) do checkInteraction(interaction) end
        return
    end

    local cellSize = InteractionService.SPATIAL_INDEX_CELL_SIZE
    local minX, maxX = math.floor((playerCoords.x - searchRange) / cellSize), math.floor((playerCoords.x + searchRange) / cellSize)
    local minY, maxY = math.floor((playerCoords.y - searchRange) / cellSize), math.floor((playerCoords.y + searchRange) / cellSize)
    local minZ, maxZ = math.floor((playerCoords.z - searchRange) / cellSize), math.floor((playerCoords.z + searchRange) / cellSize)

    local candidateCount = 0
    for cellX = minX, maxX do
        for cellY = minY, maxY do
            for cellZ = minZ, maxZ do
                local cell = spatialCells[('%d:%d:%d'):format(cellX, cellY, cellZ)]
                if cell then candidateCount = candidateCount + cell.count end
            end
        end
    end

    if candidateCount >= interactionCount * 0.5 then
        for _, interaction in pairs(InteractionService.interactions) do
            if interaction.enabled then
                local dist = #(playerCoords - vector3(interaction.x, interaction.y, interaction.z))
                if dist <= interaction.range then
                    table.insert(InteractionService.nearbyInteractions, {interaction = interaction, distance = dist})
                    if dist < closestDist then closestDist, InteractionService.closestInteraction = dist, interaction end
                end
            end
        end
        return
    end

    for cellX = minX, maxX do
        for cellY = minY, maxY do
            for cellZ = minZ, maxZ do
                local cell = spatialCells[('%d:%d:%d'):format(cellX, cellY, cellZ)]
                if cell then
                    for interactionId in pairs(cell.ids) do
                        local interaction = InteractionService.interactions[interactionId]
                        if interaction then checkInteraction(interaction) end
                    end
                end
            end
        end
    end
end

--- Use the closest interaction
function InteractionService.useClosest()
    if InteractionService.closestInteraction then
        Obelisk.emitServer('core:client:interaction-use', InteractionService.closestInteraction.id)
    end
end

--- Draw 3D text for interaction
function InteractionService.draw3DText(x, y, z, text)
    local onScreen, _x, _y = World3dToScreen2d(x, y, z)
    local px, py, pz = table.unpack(GetGameplayCamCoords())
    local dist = #(vector3(px, py, pz) - vector3(x, y, z))
    
    local scale = (1 / dist) * 2
    local fov = (1 / GetGameplayCamFov()) * 100
    scale = scale * fov
    
    if onScreen then
        SetTextScale(0.0 * scale, 0.55 * scale)
        SetTextFont(4)
        SetTextProportional(1)
        SetTextColour(255, 255, 255, 215)
        SetTextDropshadow(0, 0, 0, 0, 255)
        SetTextEdge(2, 0, 0, 0, 150)
        SetTextDropShadow()
        SetTextOutline()
        SetTextEntry("STRING")
        SetTextCentre(1)
        AddTextComponentString(text)
        DrawText(_x, _y)
    end
end

--- Main update thread
Citizen.CreateThread(function()
    while true do
        Citizen.Wait(100) -- Update every 100ms
        
        InteractionService.updateNearby()
    end
end)

--- Render thread for displaying interaction prompts
Citizen.CreateThread(function()
    while true do
        Citizen.Wait(0)
        
        if InteractionService.closestInteraction then
            local interaction = InteractionService.closestInteraction
            
            -- Draw 3D text
            local displayText = '[E] ' .. interaction.label
            InteractionService.draw3DText(interaction.x, interaction.y, interaction.z + 1.0, displayText)
        end
    end
end)

--- Request all interactions on start
Citizen.CreateThread(function()
    Wait(2000)
    Obelisk.emitServer('core:client:interaction-requestAll')
end)

--- Helper: Count table entries
function table.count(t)
    local count = 0
    for _ in pairs(t) do
        count = count + 1
    end
    return count
end

return InteractionService
