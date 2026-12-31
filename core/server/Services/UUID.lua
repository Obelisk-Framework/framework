--- UUID generation and validation for persistent and temporary framework IDs.
UUID = {}

--- Validate the framework's canonical lowercase UUIDv7 representation.
function UUID.isValid(value)
    if type(value) ~= 'string' or #value ~= 36 then return false end
    if value:sub(9, 9) ~= '-' or value:sub(14, 14) ~= '-' or
        value:sub(19, 19) ~= '-' or value:sub(24, 24) ~= '-' then
        return false
    end

    local compact = value:gsub('-', '')
    if #compact ~= 32 or compact:find('[^0-9a-f]') then return false end
    return value:sub(15, 15) == '7' and value:sub(20, 20):match('[89ab]') ~= nil
end

--- Generate a cryptographically random UUIDv7 through the server JS bridge.
--- A missing bridge or malformed export is fatal; there is no weak fallback.
function UUID.generate()
    local ok, value = pcall(function()
        return exports[GetCurrentResourceName()]:generateUuidV7()
    end)
    if not ok then
        error('[UUID] server UUIDv7 generator failed: ' .. tostring(value), 2)
    end
    if not UUID.isValid(value) then
        error('[UUID] server UUIDv7 generator returned a malformed UUID', 2)
    end
    return value
end

return UUID
