--- Pure coordinate and numeric helpers shared by client and server code.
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

return Math
