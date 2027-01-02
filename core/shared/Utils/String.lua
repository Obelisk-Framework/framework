--- Stateless string helpers shared by client and server code.
--- Example: `String.split('a,b', ',')` returns `{'a', 'b'}`.
String = String or {}

--- Trim Lua whitespace (`%s`) from both ends.
function String.trim(value)
    return (value:gsub('^%s*(.-)%s*$', '%1'))
end

--- Split on a literal non-empty delimiter, preserving empty fields.
function String.split(value, delimiter)
    if delimiter == '' then error('String.split: delimiter must not be empty', 2) end

    local result, start = {}, 1
    while true do
        local first, last = value:find(delimiter, start, true)
        if not first then
            result[#result + 1] = value:sub(start)
            return result
        end
        result[#result + 1] = value:sub(start, first - 1)
        start = last + 1
    end
end

--- Return true when `value` begins with the exact byte prefix.
function String.startsWith(value, prefix)
    return value:sub(1, #prefix) == prefix
end

--- Return true when `value` ends with the exact byte suffix.
function String.endsWith(value, suffix)
    if suffix == '' then return true end
    return value:sub(-#suffix) == suffix
end

return String
