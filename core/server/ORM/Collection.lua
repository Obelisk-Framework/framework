--- Table-backed query result lists. keyBy()/groupBy() deliberately return
--- plain dictionaries so fields like "map" remain ordinary data.
Collection = {}
Collection.__index = Collection

function Collection.new(items)
    return setmetatable(items or {}, Collection)
end

function Collection:each(callback)
    for index, item in ipairs(self) do
        callback(item, index)
    end
    return self
end

function Collection:map(callback)
    local result = {}
    for index, item in ipairs(self) do
        local value = callback(item, index)
        if value ~= nil then table.insert(result, value) end
    end
    return Collection.new(result)
end

function Collection:filter(callback)
    local result = {}
    for index, item in ipairs(self) do
        if callback(item, index) then table.insert(result, item) end
    end
    return Collection.new(result)
end

function Collection:pluck(key)
    return self:map(function(item) return item[key] end)
end

function Collection:keyBy(key)
    local result = {}
    for _, item in ipairs(self) do
        local value = item[key]
        if value ~= nil then result[value] = item end
    end
    return result
end

function Collection:groupBy(key)
    local result = {}
    for _, item in ipairs(self) do
        local value = item[key]
        if value ~= nil then
            local group = result[value]
            if not group then
                group = Collection.new()
                result[value] = group
            end
            table.insert(group, item)
        end
    end
    return result
end

return Collection
