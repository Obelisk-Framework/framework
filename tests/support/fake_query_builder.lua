--- A fake QueryBuilder.new that operates on in-memory Lua tables instead of
--- real SQL. See core/tests/permission_service_spec.lua for how this is
--- swapped in for the real global QueryBuilder around each test.
local FakeQueryBuilder = {}
FakeQueryBuilder.__index = FakeQueryBuilder

local function rowMatches(row, wheres, whereNulls)
    for _, w in ipairs(wheres) do
        local val = row[w.column]
        if w.operator == 'IN' then
            if not w.set[val] then return false end
        elseif w.operator == '=' or w.operator == '==' then
            if val ~= w.value then return false end
        elseif w.operator == '<' then
            if not (val < w.value) then return false end
        elseif w.operator == '<=' then
            if not (val <= w.value) then return false end
        elseif w.operator == '>' then
            if not (val > w.value) then return false end
        elseif w.operator == '>=' then
            if not (val >= w.value) then return false end
        elseif w.operator == '~=' or w.operator == '!=' then
            if not (val ~= w.value) then return false end
        else
            -- default to equality for backward compatibility
            if val ~= w.value then return false end
        end
    end
    for _, col in ipairs(whereNulls) do
        if row[col] ~= nil then return false end
    end
    return true
end

function FakeQueryBuilder:whereIn(column, values)
    local set = {}
    for _, v in ipairs(values) do set[v] = true end
    table.insert(self.wheres, { column = column, operator = 'IN', set = set })
    return self
end

function FakeQueryBuilder:whereRaw(sql)
    -- Parse simple backtick-quoted `column` = 'value' expressions for morphOne support.
    -- Handles the shape eagerLoadMorphOneOrMany emits: "`owner_type` = 'ATMMachine'"
    local col, val = sql:match('^`([^`]+)`%s*=%s*\'(.-)\'$')
    if col and val then
        table.insert(self.wheres, { column = col, operator = '=', value = val })
    end
    return self
end

function FakeQueryBuilder:with(path)
    table.insert(self.withPaths, path)
    return self
end

function FakeQueryBuilder:where(column, a, b)
    local operator, value
    if b ~= nil then
        operator = a
        value = b
    else
        operator = '='
        value = a
    end
    table.insert(self.wheres, { column = column, operator = operator, value = value })
    return self
end

function FakeQueryBuilder:whereNull(column)
    table.insert(self.whereNulls, column)
    return self
end

function FakeQueryBuilder:orderBy(column, direction)
    self.orderByColumn = column
    self.orderByDirection = direction or 'asc'
    return self
end

function FakeQueryBuilder:limit(n)
    self.limitCount = n
    return self
end

function FakeQueryBuilder:first()
    local match
    for _, row in ipairs(self.rows) do
        if rowMatches(row, self.wheres, self.whereNulls) then
            match = row
            break
        end
    end
    if not match then
        return nil
    end

    -- Mirror the real QueryBuilder:first() (core/server/ORM/QueryBuilder.lua),
    -- which delegates to `get()` and is therefore just as model-aware: wrap
    -- the raw row into a model instance via `model:newFromQuery` when a
    -- BaseModel has attached itself via `.model`. Kept in sync with `get()`
    -- above so `find()`/`load()` (which go through `first()`) exercise the
    -- same wrapping behavior as production instead of silently diverging.
    if self.model then
        return self.model:newFromQuery(match)
    end

    return match
end

function FakeQueryBuilder:get()
    local results = {}
    for _, row in ipairs(self.rows) do
        if rowMatches(row, self.wheres, self.whereNulls) then
            table.insert(results, row)
        end
    end

    if self.orderByColumn then
        local column, descending = self.orderByColumn, self.orderByDirection == 'desc'
        table.sort(results, function(a, b)
            if a[column] == b[column] then
                if descending then return a.id > b.id end
                return a.id < b.id
            end
            if descending then return a[column] > b[column] end
            return a[column] < b[column]
        end)
    end

    if self.limitCount and #results > self.limitCount then
        local limited = {}
        for i = 1, self.limitCount do
            limited[i] = results[i]
        end
        results = limited
    end

    -- Mirror the real QueryBuilder:get() (core/server/ORM/QueryBuilder.lua):
    -- when a BaseModel has attached itself via `.model` (set by
    -- BaseModel:newQuery()), wrap each raw row into a model instance via
    -- `model:newFromQuery`, which JSON-decodes any `casts[key] == 'json'`
    -- columns. Without this, every spec using this fake would silently
    -- exercise a different code path than production for model-backed
    -- reads (raw undecoded rows), even though `.model` was set.
    if self.model then
        local models = {}
        for _, row in ipairs(results) do
            table.insert(models, self.model:newFromQuery(row))
        end
        if #self.withPaths > 0 then
            for _, path in ipairs(self.withPaths) do
                self.model:eagerLoad(models, path)
            end
        end
        return models
    end

    return results
end

function FakeQueryBuilder:getSync()
    return self:get()
end

function FakeQueryBuilder:insert(data)
    self.nextIds[self.tableName] = (self.nextIds[self.tableName] or 0) + 1
    local id = self.nextIds[self.tableName]
    local row = { id = id }
    for k, v in pairs(data) do row[k] = v end
    table.insert(self.rows, row)
    return id
end

function FakeQueryBuilder:insertAsync(data, callback)
    local id = self:insert(data)
    if callback then callback(id) end
    return id
end

function FakeQueryBuilder:update(data)
    local affected = 0
    for _, row in ipairs(self.rows) do
        if rowMatches(row, self.wheres, self.whereNulls) then
            for k, v in pairs(data) do
                if v == Database.NULL then row[k] = nil else row[k] = v end
            end
            affected = affected + 1
        end
    end
    return affected
end

function FakeQueryBuilder:updateAsync(data, callback)
    local affected = self:update(data)
    if callback then callback(affected) end
    return affected
end

function FakeQueryBuilder:delete()
    local kept, removed = {}, 0
    for _, row in ipairs(self.rows) do
        if rowMatches(row, self.wheres, self.whereNulls) then
            removed = removed + 1
        else
            table.insert(kept, row)
        end
    end
    for i = #self.rows, 1, -1 do
        table.remove(self.rows, i)
    end
    for _, row in ipairs(kept) do
        table.insert(self.rows, row)
    end
    return removed
end

function FakeQueryBuilder:deleteAsync(callback)
    local removed = self:delete()
    if callback then callback(removed) end
    return removed
end

--- @param tables table tableName -> array of row tables (shared, mutated in place across calls)
--- @return table a QueryBuilder-shaped module (has .new(tableName) and .tables())
local function makeFakeQueryBuilderModule(tables)
    local nextIds = {}
    local Module = {}
    function Module.new(tableName)
        tables[tableName] = tables[tableName] or {}
        return setmetatable({
            tableName = tableName,
            rows = tables[tableName],
            nextIds = nextIds,
            wheres = {},
            whereNulls = {},
            withPaths = {},
        }, FakeQueryBuilder)
    end
    function Module.tables()
        return tables
    end
    function Module.quoteIdentifier(identifier)
        return '`' .. identifier .. '`'
    end
    return Module
end

return makeFakeQueryBuilderModule
