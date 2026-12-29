--- Client-side interaction spatial index tests; no FiveM runtime is required.

dofile('tests/support/fivem_stubs.lua')

local currentPosition = {x = 0, y = 0, z = 0}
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
_G.PlayerPedId = function() return 1 end
_G.GetEntityCoords = function() return vector3(currentPosition.x, currentPosition.y, currentPosition.z) end

local serverHandlers = {}
Obelisk = {
    onServer = function(name, handler) serverHandlers[name] = handler end,
    emitServer = function() end,
}

local savedCreateThread = Citizen.CreateThread
Citizen.CreateThread = function() end
dofile('core/client/Services/InteractionService.lua')
Citizen.CreateThread = savedCreateThread

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end
local function eq(actual, expected, message)
    if actual ~= expected then
        error((message or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end

local function withThreshold(threshold, fn)
    local savedThreshold = InteractionService.SPATIAL_INDEX_THRESHOLD
    InteractionService.SPATIAL_INDEX_THRESHOLD = threshold
    local ok, err = pcall(fn)
    InteractionService.SPATIAL_INDEX_THRESHOLD = savedThreshold
    if not ok then error(err, 2) end
end

local function sortedNearbyIds()
    local ids = {}
    for _, row in ipairs(InteractionService.nearbyInteractions) do
        ids[#ids + 1] = row.interaction.id
    end
    table.sort(ids)
    return ids
end

local function referenceNearby()
    local ids = {}
    local closestDistance = math.huge
    local closestId
    for _, interaction in pairs(InteractionService.interactions) do
        if interaction.enabled then
            local dx = currentPosition.x - interaction.x
            local dy = currentPosition.y - interaction.y
            local dz = currentPosition.z - interaction.z
            local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
            if distance <= interaction.range then
                ids[#ids + 1] = interaction.id
                if distance < closestDistance then
                    closestDistance = distance
                    closestId = interaction.id
                end
            end
        end
    end
    table.sort(ids)
    return ids, closestDistance, closestId
end

local function sameIds(left, right)
    if #left ~= #right then return false end
    for index = 1, #left do
        if left[index] ~= right[index] then return false end
    end
    return true
end

local function checkAgainstReference(x, y, z)
    currentPosition = {x = x, y = y, z = z}
    InteractionService.updateNearby()
    local expectedIds, expectedClosestDistance = referenceNearby()
    eq(sameIds(sortedNearbyIds(), expectedIds), true, 'indexed nearby interactions must match linear scan')
    local actualClosestDistance = math.huge
    if InteractionService.closestInteraction then
        local closest = InteractionService.closestInteraction
        local dx = x - closest.x
        local dy = y - closest.y
        local dz = z - closest.z
        actualClosestDistance = math.sqrt(dx * dx + dy * dy + dz * dz)
    end
    eq(actualClosestDistance, expectedClosestDistance, 'closest interaction must have the same minimum distance')
end

test('syncAll: threshold index preserves zero-range, nearest, and sparse-cell results', function()
    withThreshold(4, function()
        serverHandlers['core:server:interaction-syncAll']({
            [1] = {id = 1, x = 0, y = 0, z = 0, range = 0, enabled = true, label = 'Exact'},
            [2] = {id = 2, x = 2, y = 0, z = 0, range = 5, enabled = true, label = 'Nearby'},
            [3] = {id = 3, x = 1000, y = 0, z = 0, range = 2000, enabled = true, label = 'Sparse'},
            [4] = {id = 4, x = -64, y = 0, z = 0, range = 0, enabled = true, label = 'Negative cell'},
        })
        eq(InteractionService.spatialIndexActive, true)
        checkAgainstReference(0, 0, 0)
        eq(InteractionService.closestInteraction.id, 1)
        checkAgainstReference(0.1, 0, 0)
        eq(InteractionService.closestInteraction.id, 2)
        checkAgainstReference(-64, 0, 0)
        checkAgainstReference(1001, 0, 0)
    end)
end)

test('add/update/remove events maintain cells, maximum range, and threshold fallback', function()
    withThreshold(2, function()
        serverHandlers['core:server:interaction-syncAll']({
            [1] = {id = 1, x = 0, y = 0, z = 0, range = 2, enabled = true},
            [2] = {id = 2, x = 64, y = 0, z = 0, range = 0, enabled = true},
        })
        serverHandlers['core:server:interaction-add']({id = 3, x = 128, y = 0, z = 0, range = 10, enabled = true})
        eq(table.count(InteractionService.interactions), 3)
        checkAgainstReference(125, 0, 0)

        serverHandlers['core:server:interaction-update']({id = 3, x = 300, y = 0, z = 0, range = 0, enabled = true})
        checkAgainstReference(300, 0, 0)
        serverHandlers['core:server:interaction-remove'](3)
        eq(table.count(InteractionService.interactions), 2)
        eq(InteractionService.spatialIndexActive, true)
        checkAgainstReference(300, 0, 0)
        serverHandlers['core:server:interaction-remove'](2)
        eq(table.count(InteractionService.interactions), 1)
        eq(InteractionService.spatialIndexActive, false)
        checkAgainstReference(0, 0, 0)
    end)
end)

test('dense and sparse distributions match the linear reference', function()
    withThreshold(256, function()
        local interactions = {}
        for id = 1, 256 do
            interactions[id] = {
                id = id,
                x = (id % 16) * 2,
                y = math.floor(id / 16) * 2,
                z = 0,
                range = id % 7,
                enabled = id % 11 ~= 0,
            }
        end
        for id = 257, 512 do
            interactions[id] = {
                id = id,
                x = id * 100,
                y = (id % 3) * 100,
                z = (id % 5) * 10,
                range = 2,
                enabled = true,
            }
        end
        serverHandlers['core:server:interaction-syncAll'](interactions)
        eq(InteractionService.spatialIndexActive, true)
        for _, point in ipairs({
            {0, 0, 0}, {10, 10, 0}, {-65, 0, 0}, {30000, 100, 30}, {50000, 200, 0}
        }) do
            checkAgainstReference(point[1], point[2], point[3])
        end
    end)
end)

for _, currentTest in ipairs(tests) do
    local ok, err = pcall(currentTest.fn)
    if ok then
        passed = passed + 1
        print('  PASS  ' .. currentTest.name)
    else
        failures[#failures + 1] = {name = currentTest.name, err = err}
        print('  FAIL  ' .. currentTest.name .. '\n        ' .. tostring(err))
    end
end

print(('\n%d passed, %d failed'):format(passed, #failures))
os.exit(#failures > 0 and 1 or 0)
