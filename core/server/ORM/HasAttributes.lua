--- Attribute values, original snapshots, dirty tracking, and JSON casts.
HasAttributes = {}

function HasAttributes.install(BaseModel)
    --- Set attribute value
    --- @param key string
    --- @param value any
    function BaseModel:set(key, value)
        self.attributes[key] = value
    end

    --- Check if attribute has changed
    --- @param key string|nil
    --- @return boolean
    function BaseModel:isDirty(key)
        if key then
            return self.attributes[key] ~= self.original[key]
        end

        for name, value in pairs(self.attributes) do
            if value ~= self.original[name] then
                return true
            end
        end
        return false
    end

    --- Deep-copy the current attributes into the clean snapshot.
    function BaseModel:syncOriginal()
        self.original = self:copyTable(self.attributes)
    end

    --- Deep-copy a table while preserving the SQL NULL sentinel.
    --- @param t table
    --- @return table
    function BaseModel:copyTable(t)
        if t == Database.NULL then return t end

        local copy = {}
        for key, value in pairs(t) do
            if type(value) == 'table' then
                copy[key] = self:copyTable(value)
            else
                copy[key] = value
            end
        end
        return copy
    end

    --- Encode JSON-cast table attributes without mutating the input.
    --- @param attributes table
    --- @return table
    function BaseModel:encodeJsonCasts(attributes)
        local encoded = self:copyTable(attributes)
        for key, castType in pairs(self.casts or {}) do
            if castType == 'json' and type(encoded[key]) == 'table' and encoded[key] ~= Database.NULL then
                encoded[key] = json.encode(encoded[key])
            end
        end
        return encoded
    end

    --- Decode JSON-cast string attributes after a database read.
    --- Malformed JSON becomes an empty table rather than failing hydration.
    --- @param attributes table
    --- @return table
    function BaseModel:decodeJsonCasts(attributes)
        for key, castType in pairs(self.casts or {}) do
            if castType == 'json' and type(attributes[key]) == 'string' then
                local ok, decoded = pcall(json.decode, attributes[key])
                attributes[key] = (ok and decoded) or {}
            end
        end
        return attributes
    end
end

return HasAttributes
