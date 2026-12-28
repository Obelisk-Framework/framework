--- Run from the repository root with `lua5.4 scripts/benchmark-client-interactions.lua`.
--- Compares updateNearby() with a linear reference using the same stubs and data.

dofile('tests/support/fivem_stubs.lua')
local position = {x = 0, y = 0, z = 0}
local function vector3(x, y, z)
    return setmetatable({x = x, y = y, z = z}, {
        __sub = function(left, right)
            local dx, dy, dz = left.x - right.x, left.y - right.y, left.z - right.z
            return setmetatable({distance = math.sqrt(dx * dx + dy * dy + dz * dz)}, {
                __len = function(value) return value.distance end
            })
        end
    })
end
_G.vector3 = vector3
PlayerPedId = function() return 1 end
GetEntityCoords = function() return vector3(position.x, position.y, position.z) end

local handlers = {}
Obelisk = {onServer = function(name, callback) handlers[name] = callback end}
Citizen.CreateThread = function() end
dofile('core/client/Services/InteractionService.lua')

local originalPrint = print
local queryCount = 300
local function linearUpdateNearby()
    local playerCoords = GetEntityCoords(PlayerPedId())
    local nearby = {}
    local closestDistance = math.huge
    local closestInteraction
    for _, interaction in pairs(InteractionService.interactions) do
        if interaction.enabled then
            local interactionCoords = vector3(interaction.x, interaction.y, interaction.z)
            local distance = #(playerCoords - interactionCoords)
            if distance <= interaction.range then
                table.insert(nearby, {interaction = interaction, distance = distance})
                if distance < closestDistance then
                    closestDistance = distance
                    closestInteraction = interaction
                end
            end
        end
    end
    return #nearby, closestInteraction
end

local function runBenchmark(count, dense)
    local interactions = {}
    for index = 1, count do
        local x, y
        if dense then
            x = (index % 50) * 0.2
            y = math.floor(index / 50) * 0.2
        else
            x = (index % 250) * 80
            y = math.floor(index / 250) * 80
        end
        interactions[index] = {
            id = index,
            x = x,
            y = y,
            z = 0,
            range = 2,
            enabled = true,
        }
    end
    handlers['core:server:interaction-syncAll'](interactions)

    local started = os.clock()
    local linearHits = 0
    local linearNearest = 0
    for index = 1, queryCount do
        if dense then
            position = {x = ((index * 7) % 50) * 0.2, y = ((index * 11) % 50) * 0.2, z = 0}
        else
            position = {x = ((index * 97) % 250) * 80, y = math.floor(((index * 97) % count) / 250) * 80, z = 0}
        end
        local hits, closest = linearUpdateNearby()
        linearHits = linearHits + hits
        if closest then
            local dx, dy = closest.x - position.x, closest.y - position.y
            linearNearest = linearNearest + math.sqrt(dx * dx + dy * dy)
        end
    end
    local linearTime = os.clock() - started

    started = os.clock()
    local indexedHits = 0
    local indexedNearest = 0
    for index = 1, queryCount do
        if dense then
            position = {x = ((index * 7) % 50) * 0.2, y = ((index * 11) % 50) * 0.2, z = 0}
        else
            position = {x = ((index * 97) % 250) * 80, y = math.floor(((index * 97) % count) / 250) * 80, z = 0}
        end
        InteractionService.updateNearby()
        indexedHits = indexedHits + #InteractionService.nearbyInteractions
        if InteractionService.closestInteraction then
            local closest = InteractionService.closestInteraction
            local dx, dy = closest.x - position.x, closest.y - position.y
            indexedNearest = indexedNearest + math.sqrt(dx * dx + dy * dy)
        end
    end
    local queryTime = os.clock() - started

    assert(linearHits == indexedHits, ('result mismatch for %d interactions'):format(count))
    assert(math.abs(linearNearest - indexedNearest) < 0.000001, ('nearest mismatch for %d interactions'):format(count))
    originalPrint(('layout=%-6s n=%-5d indexed=%-5s linear=%7.3fms updateNearby=%7.3fms speedup=%5.2fx hits=%d'):format(
        dense and 'dense' or 'sparse',
        count,
        tostring(InteractionService.spatialIndexActive),
        linearTime * 1000,
        queryTime * 1000,
        queryTime > 0 and linearTime / queryTime or 0,
        indexedHits
    ))
end

for _, count in ipairs({100, 255, 256, 1000, 10000}) do
    runBenchmark(count, false)
end
for _, count in ipairs({1000, 10000}) do
    runBenchmark(count, true)
end
