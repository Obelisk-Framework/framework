--- Minimal FiveM / CitizenFX global stubs.
--- These let the *pure* ORM layer (Database, QueryBuilder, Schema, BaseModel)
--- be loaded and unit tested under a vanilla Lua interpreter, without a running
--- FiveM server. Only the globals those files actually touch are stubbed;
--- network / native / NUI behaviour is intentionally out of scope.

-- FiveM vector types — minimal stubs so tests can construct coord values.
_G.vector3 = _G.vector3 or function(x, y, z)
    return { x = x, y = y, z = z }
end
_G.vector2 = _G.vector2 or function(x, y)
    return { x = x, y = y }
end
_G.vector4 = _G.vector4 or function(x, y, z, w)
    return { x = x, y = y, z = z, w = w }
end

_G.Citizen = _G.Citizen or {
    -- Run threads synchronously so async helpers are testable if needed.
    CreateThread = function(fn) fn() end,
    Wait = function() end,
}

_G.exports = _G.exports or setmetatable({}, {__index = function() return {} end})

-- Deterministic UUIDs for service specs that load a service in isolation.
-- uuid_orm_spec separately loads the real UUID service and checks its export.
if not _G.UUID then
    local uuidCounter = 0
    _G.UUID = {
        isValid = function(value)
            if type(value) ~= 'string' or #value ~= 36 or value:sub(9, 9) ~= '-' or
                value:sub(14, 14) ~= '-' or value:sub(19, 19) ~= '-' or value:sub(24, 24) ~= '-' then
                return false
            end
            local compact = value:gsub('-', '')
            return #compact == 32 and compact:find('[^0-9a-f]') == nil and
                value:sub(15, 15) == '7' and value:sub(20, 20):match('[89ab]') ~= nil
        end,
        generate = function()
            uuidCounter = uuidCounter + 1
            return string.format('00000000-0000-7000-8000-%012x', uuidCounter)
        end,
    }
end

-- No MySQL connector is present in tests. Tests that need query execution
-- install their own spy over Database.executeQuery / Database.querySync;
-- individual tests override GetResourceState when they exercise connector
-- detection.
_G.GetResourceState = _G.GetResourceState or function() return 'stopped' end
_G.GetConvar = _G.GetConvar or function(_, default) return default end
_G.GetConvarInt = _G.GetConvarInt or function(_, default) return default end
_G.IsDuplicityVersion = _G.IsDuplicityVersion or function() return true end
_G.GetPlayerName = _G.GetPlayerName or function(source) return 'Player' .. tostring(source) end
_G.GetPlayerIdentifierByType = _G.GetPlayerIdentifierByType or function(source, idType)
    return idType .. ':fake-' .. tostring(source)
end
_G.RegisterNetEvent = _G.RegisterNetEvent or function() end
_G.AddEventHandler = _G.AddEventHandler or function() end
_G.TriggerEvent = _G.TriggerEvent or function() end
_G.TriggerServerEvent = _G.TriggerServerEvent or function() end
_G.TriggerClientEvent = _G.TriggerClientEvent or function() end
_G.AddStateBagChangeHandler = _G.AddStateBagChangeHandler or function() end

--- Minimal but real JSON encode/decode. Good enough for flat/simple-nested
--- fixtures in the test suite; not a general-purpose JSON library (no
--- unicode escapes, no scientific notation). Only exists here because the
--- real FXServer `json` global isn't available under a vanilla Lua
--- interpreter, and BaseModel's JSON casts (see BaseModel.lua) need
--- something that actually round-trips to be testable at all.
if not _G.json then
    local function encodeValue(v)
        local t = type(v)
        if v == nil then
            return 'null'
        elseif t == 'boolean' then
            return v and 'true' or 'false'
        elseif t == 'number' then
            return tostring(v)
        elseif t == 'string' then
            return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
        elseif t == 'table' then
            local n = 0
            local isArray = true
            for k in pairs(v) do
                n = n + 1
                if type(k) ~= 'number' or k ~= math.floor(k) or k < 1 then
                    isArray = false
                end
            end
            if n == 0 then
                return '{}'
            elseif isArray then
                local parts = {}
                for i = 1, n do
                    parts[i] = encodeValue(v[i])
                end
                return '[' .. table.concat(parts, ',') .. ']'
            else
                local parts = {}
                for k, val in pairs(v) do
                    table.insert(parts, '"' .. tostring(k) .. '":' .. encodeValue(val))
                end
                return '{' .. table.concat(parts, ',') .. '}'
            end
        end
        return 'null'
    end

    local decodeValue

    local function skipSpace(s, i)
        while i <= #s and s:sub(i, i):match('%s') do
            i = i + 1
        end
        return i
    end

    decodeValue = function(s, i)
        i = skipSpace(s, i)
        local c = s:sub(i, i)
        if c == '{' then
            local obj = {}
            i = skipSpace(s, i + 1)
            if s:sub(i, i) == '}' then
                return obj, i + 1
            end
            while true do
                local key, ni = decodeValue(s, i)
                i = skipSpace(s, ni)
                i = i + 1 -- skip ':'
                local val, ni2 = decodeValue(s, i)
                obj[key] = val
                i = skipSpace(s, ni2)
                if s:sub(i, i) == ',' then
                    i = skipSpace(s, i + 1)
                else
                    break
                end
            end
            return obj, i + 1
        elseif c == '[' then
            local arr = {}
            i = skipSpace(s, i + 1)
            if s:sub(i, i) == ']' then
                return arr, i + 1
            end
            while true do
                local val, ni = decodeValue(s, i)
                table.insert(arr, val)
                i = skipSpace(s, ni)
                if s:sub(i, i) == ',' then
                    i = skipSpace(s, i + 1)
                else
                    break
                end
            end
            return arr, i + 1
        elseif c == '"' then
            i = i + 1
            local buf = {}
            while s:sub(i, i) ~= '"' do
                if s:sub(i, i) == '\\' then
                    table.insert(buf, s:sub(i + 1, i + 1))
                    i = i + 2
                else
                    table.insert(buf, s:sub(i, i))
                    i = i + 1
                end
            end
            return table.concat(buf), i + 1
        elseif c == 't' then
            return true, i + 4
        elseif c == 'f' then
            return false, i + 5
        elseif c == 'n' then
            return nil, i + 4
        else
            local numStr = s:match('^%-?%d+%.?%d*', i)
            if not numStr then
                error('json.decode: unexpected character at position ' .. i)
            end
            return tonumber(numStr), i + #numStr
        end
    end

    _G.json = {
        encode = encodeValue,
        decode = function(s)
            if type(s) ~= 'string' or s == '' then
                error('json.decode: invalid input')
            end
            local value = decodeValue(s, 1)
            return value
        end,
    }
end

-- Resource-relative file natives, backed by a real temp directory so
-- core/server/Services/storage/local.lua's tests exercise real file I/O.
-- Not resource-name-aware (single global root) — fine for this test suite,
-- which only ever runs as one "resource" at a time.
local RESOURCE_FILE_ROOT = os.tmpname()
os.remove(RESOURCE_FILE_ROOT) -- os.tmpname() creates the file; we want it as a directory
os.execute('mkdir -p ' .. RESOURCE_FILE_ROOT)

_G.GetCurrentResourceName = _G.GetCurrentResourceName or function() return 'core' end

_G.GetResourcePath = _G.GetResourcePath or function(_) return RESOURCE_FILE_ROOT end

local function ensureParentDir(fullPath)
    local dir = fullPath:match('(.*/)')
    if dir then os.execute('mkdir -p ' .. dir) end
end

_G.SaveResourceFile = _G.SaveResourceFile or function(_, path, data, _len)
    local full = RESOURCE_FILE_ROOT .. '/' .. path
    ensureParentDir(full)
    local f = io.open(full, 'wb')
    if not f then return false end
    f:write(data)
    f:close()
    return true
end

_G.LoadResourceFile = _G.LoadResourceFile or function(_, path)
    local full = RESOURCE_FILE_ROOT .. '/' .. path
    local f = io.open(full, 'rb')
    if not f then return nil end
    local data = f:read('*a')
    f:close()
    return data
end

_G.RemoveResourceFile = _G.RemoveResourceFile or function(_, path)
    local full = RESOURCE_FILE_ROOT .. '/' .. path
    return os.remove(full) ~= nil
end

-- PerformHttpRequest(url, callback, method, data, headers). Real FXServer
-- calls back asynchronously; here it calls back synchronously (same trick
-- Citizen.CreateThread's stub above uses) so storage_s3_spec.lua's
-- Citizen.Await(promise) pattern still works without ever actually waiting.
-- Tests install their own _G.PerformHttpRequest override when they need to
-- assert on the request that was made or control the response.
_G.PerformHttpRequest = _G.PerformHttpRequest or function(_url, callback, _method, _data, _headers)
    callback(200, '', {})
end

-- Minimal synchronous promise + Citizen.Await, matching this file's existing
-- Citizen.CreateThread stub's synchronous style. Real FXServer promises are
-- async; here, since PerformHttpRequest's stub above calls its callback
-- immediately (before PerformHttpRequest even returns), :resolve() always
-- fires before Citizen.Await(p) is ever called, so a simple captured-value
-- object is enough — no real scheduling needed.
_G.promise = _G.promise or {
    new = function()
        local p = { _resolved = false, _value = nil }
        function p:resolve(value) self._resolved = true; self._value = value end
        return p
    end,
}
-- NOTE: this stub only proves correctness when the promise resolves before
-- Await is called (i.e. when PerformHttpRequest's test stub calls back
-- synchronously) — it does not prove the real async path works; that
-- requires a live FXServer.
_G.Citizen.Await = _G.Citizen.Await or function(p)
    if not p._resolved then
        error('Citizen.Await stub: promise was never resolved (PerformHttpRequest stub must call its callback synchronously)', 2)
    end
    return p._value
end

-- SetHttpHandler(fn) registers fn as THE http handler for this resource.
-- Real FXServer calls it with (req, res) per request. The stub just records
-- the last-registered handler so tests can invoke it directly with fake
-- req/res tables — see tests/storage_upload_handler_spec.lua for the shape
-- those fakes take.
_G._registeredHttpHandler = nil
_G.SetHttpHandler = _G.SetHttpHandler or function(fn)
    _G._registeredHttpHandler = fn
end
