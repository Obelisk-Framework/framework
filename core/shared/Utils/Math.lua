--- Pure coordinate and numeric helpers shared by client and server code.
--- Examples: Math.clamp(12, 0, 10) -> 10; Math.lerp(0, 10, 0.5) -> 5.
Math = Math or {}

--- Return the squared 3D distance between two vector3/table points.
--- Both points must expose x, y, and z fields.
--- @param a vector3|table
--- @param b vector3|table
--- @return number
function Math.distanceSquared(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return dx * dx + dy * dy + dz * dz
end

--- Return the 3D distance between two vector3/table points.
--- @param a vector3|table
--- @param b vector3|table
--- @return number
function Math.distance(a, b)
    return math.sqrt(Math.distanceSquared(a, b))
end

--- Test whether two vector3/table points are within an inclusive radius.
--- A negative radius never matches.
--- @param a vector3|table
--- @param b vector3|table
--- @param maxDistance number
--- @return boolean
function Math.isWithinDistance(a, b, maxDistance)
    return maxDistance >= 0 and Math.distanceSquared(a, b) <= maxDistance * maxDistance
end

--- Clamp to inclusive bounds; `min` must not exceed `max`.
function Math.clamp(value, min, max)
    if min > max then error('Math.clamp: min must be <= max', 2) end
    return math.max(min, math.min(max, value))
end

--- Round to decimal places; midpoints go away from zero. `decimals` defaults to 0.
function Math.round(value, decimals)
    if decimals == nil then decimals = 0 end
    if type(decimals) ~= 'number' or decimals < 0 or decimals % 1 ~= 0 then
        error('Math.round: decimals must be a non-negative integer', 2)
    end

    local scale = 10 ^ decimals
    local scaled = value * scale
    local rounded = scaled >= 0 and math.floor(scaled + 0.5) or math.ceil(scaled - 0.5)
    return rounded / scale
end

--- Linearly interpolate; `t` is not clamped.
function Math.lerp(a, b, t)
    return a + (b - a) * t
end

--- Normalize degrees to the half-open range [0, 360).
function Math.normalizeHeading(degrees)
    return degrees % 360.0
end

return Math
