--- Stateless table helpers shared by client and server code.
--- Example: `Table.merge(defaults, overrides)` returns a shallow new table.
Table = Table or {}

local function copyValue(value, seen)
    if type(value) ~= 'table' then return value end
    if seen[value] then return seen[value] end

    local copy = {}
    seen[value] = copy
    for key, item in pairs(value) do
        copy[copyValue(key, seen)] = copyValue(item, seen)
    end
    return copy
end

--- Deep-copy keys and values, preserving cycles and aliases; metatables are omitted.
function Table.deepCopy(value)
    return copyValue(value, {})
end

--- Return a shallow, non-mutating merge; right-hand keys win.
function Table.merge(left, right)
    local merged = {}
    for key, value in pairs(left) do merged[key] = value end
    for key, value in pairs(right) do merged[key] = value end
    return merged
end

--- Return true when the table has no keys.
function Table.isEmpty(value)
    return next(value) == nil
end

--- Return true when any table value equals `expected`.
function Table.contains(value, expected)
    for _, item in pairs(value) do
        if item == expected then return true end
    end
    return false
end

--- Return an array of keys; iteration order is unspecified.
function Table.keys(value)
    local result = {}
    for key in pairs(value) do result[#result + 1] = key end
    return result
end

--- Return an array of values; iteration order is unspecified.
function Table.values(value)
    local result = {}
    for _, item in pairs(value) do result[#result + 1] = item end
    return result
end

return Table
