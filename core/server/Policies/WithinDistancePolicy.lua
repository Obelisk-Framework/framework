--- WithinDistance Policy
--- Checks if player is within distance of coordinates

WithinDistancePolicy = {}

--- @param coords vector3
--- @param target table {x, y, z}
--- @param maxDistance number
--- @return boolean
function WithinDistancePolicy.isWithinDistance(coords, target, maxDistance)
    local dx, dy, dz = coords.x - target.x, coords.y - target.y, coords.z - target.z
    return maxDistance >= 0 and dx * dx + dy * dy + dz * dz <= maxDistance * maxDistance
end

--- Policy validator function
--- @param player Player
--- @param resource table Resource being accessed {type, id}
--- @param config table Configuration from pivot data
--- @return boolean allowed
--- @return string reason Optional denial reason
local function withinDistanceValidator(player, resource, config)
    local maxDist = config.distance or 5.0
    local coords = config.coords -- {x, y, z}

    if not coords then
        return false, 'Invalid distance check configuration'
    end

    local playerCoords = PlayerService.getPosition(player)
    if not playerCoords then
        return false, 'Player is unavailable'
    end

    if not WithinDistancePolicy.isWithinDistance(playerCoords, coords, maxDist) then
        return false, 'You are too far away'
    end
    
    return true
end

-- Register the policy
PolicyService.register('withinDistance', withinDistanceValidator, {
    description = 'Checks if player is within distance of coordinates'
})

print('[Policy] Registered withinDistance policy')
