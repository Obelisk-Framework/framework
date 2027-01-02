--- Shared storage for code-defined actions and policies.
--- This module intentionally exposes operations, not the registry tables.
InternalDefinitionRegistry = (function()
    local definitions = {
        action = {},
        policy = {},
    }
    local synchronized = false

    local function callerSource()
        local info = debug and debug.getinfo and debug.getinfo(4, 'Sl')
        if not info then return 'unknown source' end
        return tostring(info.short_src or info.source or 'unknown source')
            .. ':' .. tostring(info.currentline or '?')
    end

    local function register(kind, identifier, definition)
        local byIdentifier = definitions[kind]
        if not byIdentifier then
            error('InternalDefinitionRegistry: invalid definition kind ' .. tostring(kind), 2)
        end
        if type(identifier) ~= 'string' or identifier == '' then
            error('InternalDefinitionRegistry: identifier must be a non-empty string', 2)
        end

        local source = callerSource()
        local existing = byIdentifier[identifier]
        if existing then
            local serviceName = kind == 'action' and 'ActionService' or 'PolicyService'
            print(('[%s] Duplicate %s identifier "%s" from %s; already registered from %s. Keeping the first definition.')
                :format(serviceName, kind, identifier, source, existing.source))
            return false
        end

        byIdentifier[identifier] = { definition = definition, source = source }
        return true
    end

    local function get(kind, identifier)
        local byIdentifier = definitions[kind]
        local entry = byIdentifier and byIdentifier[identifier]
        return entry and entry.definition or nil
    end

    local function all(kind)
        local result = {}
        for identifier, entry in pairs(definitions[kind] or {}) do
            result[identifier] = entry.definition
        end
        return result
    end

    local function unregister(kind, identifier)
        local byIdentifier = definitions[kind]
        if not byIdentifier then return false end
        byIdentifier[identifier] = nil
        return true
    end

    return {
        register = register,
        get = get,
        all = all,
        unregister = unregister,
        isSynchronized = function() return synchronized end,
        setSynchronized = function(value) synchronized = value == true end,
    }
end)()

return InternalDefinitionRegistry
